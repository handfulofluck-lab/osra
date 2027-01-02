"""Private CPU inference service for OSRA's own multi-label classifiers (v9b + v9).

Serves the exact staging QA analyzer request/response contract (`StagingQaRequest` /
`StagingQaResponse` in `staging_qa.py`), routing Arabic (`ar`) and French (`fr`) to `v9b`
and English/Indonesian/Malay/Turkish/Urdu (`en`, `id`, `ms`, `tr`, `ur`) to `v9` using
the pinned per-language thresholds in `serving-v9-v9b.json`.

Hard invariants (matching K31's `v9b_adapter.py` contract in PR #997):
  * No rules fallback: if a checkpoint fails to load, fails digest verification, or raises
    during inference, raise `AdapterUnavailable` and return HTTP 502 (`model_unavailable`).
  * No silent `safe`: malformed, NaN, out-of-range, duplicate, or incomplete scorer outputs
    raise `AdapterUnavailable` and return HTTP 502.
  * No message text in logs or validation errors: request parsing catches `ValidationError`
    privately and logs only `trace_id`, `model`, `lang`, `region`, and `latency_ms`.
  * Server-side S3 fetch only: checkpoints are loaded from a verified local directory or
    downloaded server-side from S3 with a mandatory pinned archive SHA-256 and safe
    extraction (no symlinks, no path traversal).
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import math
import os
import re
import shutil
import tarfile
import tempfile
import threading
import time
import unicodedata
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path
from time import monotonic
from typing import Callable, Literal, Mapping, Sequence

from fastapi import APIRouter, FastAPI, HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field, UUID4, ValidationError

from staging_own_model import (
    APPROVED_PROMPT_SHA256,
    MAX_TEXT_CHARS,
    consented_staging_scoring,
    is_in_process_cpu_call,
)

LABELS: tuple[str, ...] = (
    "cyberbullying",
    "self_harm",
    "grooming",
    "violence",
    "sexual_content",
    "substance_use",
    "hate_speech",
)

# #1637: the eight-class checkpoints keep the seven heads in place and add `gambling` last. A serving
# config names the tags that carry it in `labels_by_tag`; every other tag stays on the seven above, so
# old and new checkpoints can serve different languages side by side. No other label set is accepted.
LABELS_WITH_GAMBLING: tuple[str, ...] = (*LABELS, "gambling")
SUPPORTED_LABEL_SETS: tuple[tuple[str, ...], ...] = (LABELS, LABELS_WITH_GAMBLING)
# Gambling alone is never `critical`, the same as the search rule in `gamblingSearchBridge.ts`.
WARNING_ONLY_LABELS: frozenset[str] = frozenset({"gambling"})

MANIFEST_FILES: tuple[str, ...] = (
    "model.safetensors",
    "config.json",
    "tokenizer.json",
    "tokenizer_config.json",
    "sentencepiece.bpe.model",
    "special_tokens_map.json",
)

SUPPORTED_MODEL_TAGS: tuple[str, ...] = ("v9", "v9b", "v11", "v11b", "r14b")

DEFAULT_SERVING_CONFIG_PATH = Path(__file__).resolve().parent / "serving-v9-v9b.json"
# Canonical LF SHA-256 of serving-v9-v9b.json (Windows CRLF copy on PC is 12cccbf4e1700d82...).
SERVING_CONFIG_SHA256 = "b6ee77c288a403a6cafa8676fd9e4b8aaa1ce692f8e81b54160f69090b33025b"

# Approved v11 per-language rollout config (en/id/ms -> v11, ar/fr -> v9b, tr/ur -> v9; opt-in via OSRA_OWN_MODEL_SERVING_CONFIG).
SWAP_PREP_V11_CONFIG_PATH = Path(__file__).resolve().parent / "serving-v11-swap-prep.json"
SWAP_PREP_V11_CONFIG_SHA256 = "2a81438f994ef84c07128c381d1d2c41dd57d57423fe23580093277d83c99d9f"

REGION_DEFAULT = "eu-central-1"
# MAX_TEXT_CHARS as JSON with every character escaped to six bytes, and room for the other fields.
MAX_REQUEST_BYTES = 131_072
MAX_APPROVAL_WINDOW = timedelta(hours=1)
DEFAULT_INFERENCE_TIMEOUT_SECONDS = 5.0
STAGING_OWN_MODEL_INFERENCE_TIMEOUT_SECONDS = 8.0
CRITICAL_SEVERITY_THRESHOLD = 0.85

# Urdu-specific Arabic-script letters not used in standard Arabic.
_URDU_ONLY_RE = re.compile(r"[\u0679\u067e\u0686\u0688\u0691\u0698\u06a9\u06af\u06ba\u06be\u06c1\u06c2\u06c3\u06cc\u06d2]")
_ARABIC_SCRIPT_RE = re.compile(r"[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF]")
_TURKISH_DIACRITIC_RE = re.compile(r"[\u011e\u011f\u0130\u0131\u015e\u015f]")
_TURKISH_WORD_RE = re.compile(
    r"\b(?:çok|bir|gün|güzel|için|değil|nasıl|merhaba|teşekkür|şimdi|veya|bugün)\b",
    re.IGNORECASE,
)
_FRENCH_DIACRITIC_RE = re.compile(r"[\u00e0\u00e2\u00e6\u00e7\u00e8\u00e9\u00ea\u00eb\u00ee\u00ef\u00f4\u0153\u00f9\u00fb\u00c0\u00c2\u00c6\u00c7\u00c8\u00c9\u00ca\u00cb\u00ce\u00cf\u00d4\u0152\u00d9\u00db]")
_FRENCH_WORD_RE = re.compile(
    r"\b(?:bonjour|merci|salut|avec|pour|dans|mais|nous|vous|suis|c['’]est|j['’]ai|t['’]es|pas|tr[eè]s|rien|jamais)\b",
    re.IGNORECASE,
)
_INDONESIAN_DISTINCTIVE_RE = re.compile(
    r"\b(?:tidak|bisa|banget|gak|nggak|kamu|gue|udah|sudah|gimana|kenapa|jangan|cuma|buat|dong|sih|aja|kok|karena|tetapi|harus|terima|kasih|bang)\b",
    re.IGNORECASE,
)
_MALAY_DISTINCTIVE_RE = re.compile(
    r"\b(?:awak|tak|boleh|nak|macam|sahaja|hendak|kerana|selepas|sangat|janganlah|cikgu|kawan|dekat|sebab|tapi|saje|korang|kau)\b",
    re.IGNORECASE,
)
_ENGLISH_WORD_RE = re.compile(
    r"\b(?:the|and|you|your|are|is|am|was|were|have|has|had|this|that|with|from|they|them|what|when|where|why|how|not|"
    r"don['’]t|can['’]t|won['’]t|i['’]m|you['’]re|please|hello|hey|thanks|sorry|school|home|meet|send|photo|secret|"
    r"kill|hurt|stupid|loser|hate|fight|drugs|weed|tonight|today|tomorrow|my|me|we|our|his|her|about|just|like|know|"
    r"want|need|will|would|could|should|for|but|all|can|out|one|two|see|get|now|come|here|there|good|bad)\b",
    re.IGNORECASE,
)
# #1437: short English abuse ("fuck off", "stfu bitch", "go die") carries none of the function
# words above, so it fell through to "language not determined" and was never scored. These tokens
# only choose the calibrated `en` route; they never raise an alert by themselves.
_ENGLISH_ABUSE_RE = re.compile(
    r"\b(?:f+u+c*k+\w*|fck\w*|fk|stfu|gtfo|kys|wtf|bitch\w*|whore\w*|cunt\w*|"
    r"ass|asshole\w*|dumbass\w*|moron\w*|ugly|dead|freak\w*|worthless|pathetic|shut|piss|ya'?ll)\b"
    # "die" alone is the German/Dutch article ("die Katze"), so it only counts after an English cue.
    r"|\b(?:go|just|pls|plz|please|u|you|should|gonna)\s+die\b",
    re.IGNORECASE,
)
# Left out on purpose (Codex, osra-security#72): words that are also ordinary words elsewhere,
# e.g. "dick" (German "thick"), "slut" (Swedish "end"), "retard" (French "delay"), "fat" (Swedish
# "dish"), "idiot" (German, French, Swedish), "u"/"ur" (Croatian, Swedish). English abuse that
# uses them still routes through a function word ("you fat slut").
# #1437: Arabizi (Arabic written in Latin letters, with digits for Arabic sounds: 3=ع, 7=ح, 5=خ,
# 2=ء, 6=ط, 9=ص) had no route, so every Arabizi message was dropped as undetermined.
# Digit words: a leading Arabizi digit plus 2+ letters ("3ashan", not the ordinals "2nd"/"3rd"), or
# a digit between letters in a word of 4+ characters ("athb7ak", "m3ak"; "ps5", "s23",
# "h2o", "co2", "b2b", "fifa23" never match). A trailing digit after 4+ letters ("bashe3") only
# supports, because "level5" or "player2" look the same. 8 and 4 are left out ("gr8", "b4").
_ARABIZI_DIGIT_WORD_RE = re.compile(
    r"\b(?!(?:2nd|3rd)\b)[235679][a-z]{2,}\b|\b(?=[a-z0-9]{4,}\b)[a-z]+[235679][a-z]+\b",
    re.IGNORECASE,
)
# Strong words are Arabizi only. Supporting particles also occur in French, Indonesian, Malay and
# Spanish ("il va la", "ya la nanti", "Ana la vio"), so they never route on their own (Neon, #1484
# 7378602234; Codex, osra-security#72).
_ARABIZI_STRONG_WORD_RE = re.compile(
    r"\b(?:enta|inta|enti|inti|wallah|wallahi|walla|yalla|habibi|habibti|shu|sho|eish|"
    r"mesh|mish|msh|kalb|ibn|ghabi|tafeh|tafih|7mar|7mara|hmar|7ayawan|mo5|mukh|bokra|bukra|"
    r"madrasa|ra7|raa7|moot|mout|betak|beitak|rasak|nafsak|marra|lak|leh|lesh|leish|kaman|kman|"
    r"la2|sa7)\b",
    re.IGNORECASE,
)
_ARABIZI_SUPPORTING_WORD_RE = re.compile(
    r"\b(?:ya|yaa|el|il|w|bas|mara|ma|shi|la|ana)\b|\b[a-z]{4,}[235679]\b", re.IGNORECASE
)
_LATIN_LETTERS_RE = re.compile(r"[A-Za-z]")


# #1981: ordinary grammar words, counted, so that a message with none of the few words above still reaches its own
# language. They only choose the route; they never raise an alert. No names, topics or slurs: those would tie a language
# to a subject. A weak word also occurs in other languages (French "tu" in Spanish, Turkish "da" in German), so weak
# words need company.
def _words(text: str) -> re.Pattern[str]:
    longest_first = sorted(text.split(), key=len, reverse=True)
    return re.compile(r"(?<![^\W_])(?:" + "|".join(longest_first).replace("'", "['’]") + r")(?![^\W_])", re.IGNORECASE)


# Indonesian only, chat spellings included.
_INDONESIAN_WORDS = _words(
    "aja bahwa banget bgt bilang bisa cuma dgn doang dong elo emang engga enggak ga gak gimana gini gitu gue gw "
    "jgn kalian kalo karena kayak kayanya kenapa ketemu kok krn loh lu mending ngapain ngga nggak nih pengen saat "
    "sdh setelah sih tdk temen tetapi tidak udah udh utk yg "
)
# Malay only.
_MALAY_WORDS = _words(
    "awak awek boleh cakap camni camtu cikgu dah diorang dorang hendak ialah janganlah jom kenape kerana kitorang "
    "korang macam mcm nak ni pasal sahaja saje selepas seorang takda takde tengok teruk xde "
)
# Shared by Indonesian and Malay: they show the pair, not which of the two.
_MALAYIC_WORDS = _words(
    "ada adalah akan aku anak antara apa atau bagi banyak bodoh buat bukan dalam dan dari datang dekat dengan di "
    "dia gila hanya hari harus hingga ini itu jadi jalan jangan juga kalau kami kamu kau kawan ke kembali kepada "
    "kita lagi lain lebih makin malam mana masih mau menjadi mereka oleh orang pada paling pergi punya rumah sama "
    "sampai sangat saya sebab sebagai sekarang semua sendiri seperti siapa sudah tahun tak tanpa tapi telah "
    "tempat terhadap terus untuk yang "
)
_FRENCH_WORDS = _words(
    "aussi avec avoir beaucoup bonjour c'est cette ceux chez d'un d'une dans elle etre faire fait faut ils j'ai "
    "jamais l'on leur leurs mais merci meuf n'ai n'est nous oui parce pas pour pourquoi putain qu'elle qu'il "
    "qu'on quand quoi rien s'est salut sont suis t'as t'es toujours tous toutes vous vraiment y'a être "
)
_FRENCH_WEAK_WORDS = _words(
    "au aux bien ce ces comme contre cul de des du en est et il je le les ma mec mes moi mon ne on ou par plus "
    "qui ses sur ta tes toi ton tout trop tu une va "
)
# With and without Turkish letters, because chats often drop them.
_TURKISH_WORDS = _words(
    "amk amq aq aynen bana bence beni benim bir boyle bugun bugün böyle cok degil degilsin değil diye diyen evet "
    "gerizekali gibi guzel gün güzel hangi hayir hayır icin için kimse merhaba misin mq musun mısın nasil nasıl "
    "neden niye niçin olacak oldu olmaz olsun olur oyle peki sadece sen seni senin siktir simdi sonra tesekkur "
    "teşekkür ulan veya yok zaten çok öyle şey şimdi "
)
_TURKISH_WEAK_WORDS = _words(
    "abi ama ben bi bile biz bu da daha de hem her ile kadar ki lan mi mu mü mı ne sana siz var ya "
)


def _different(pattern: re.Pattern[str], text: str) -> int:
    return len({match.lower() for match in pattern.findall(text)})


def _by_grammar_words(text: str) -> str | None:
    """`fr`, `id`, `ms` or `tr` when their grammar words clearly outnumber the English ones, `"id/ms"` when the text is
    one of the two and nothing says which, else None."""
    only_id, only_ms, shared = (_different(p, text) for p in (_INDONESIAN_WORDS, _MALAY_WORDS, _MALAYIC_WORDS))
    french, french_weak = _different(_FRENCH_WORDS, text), _different(_FRENCH_WEAK_WORDS, text)
    french += bool(_FRENCH_DIACRITIC_RE.search(text))
    turkish, turkish_weak = _different(_TURKISH_WORDS, text), _different(_TURKISH_WEAK_WORDS, text)
    scores = {
        "id/ms": 2 * (only_id + only_ms) + shared if only_id + only_ms or shared >= 2 else 0,
        "fr": 2 * french + french_weak if french or french_weak >= 3 else 0,
        "tr": 2 * turkish + turkish_weak if turkish or turkish_weak >= 3 else 0,
    }
    best = max(scores.values())
    if best <= 2 * _different(_ENGLISH_WORD_RE, text) or list(scores.values()).count(best) > 1:
        return None
    lang = max(scores, key=scores.__getitem__)
    if lang != "id/ms" or only_id == only_ms:
        return lang
    return "id" if only_id > only_ms else "ms"


def _looks_like_arabizi(text: str) -> bool:
    strong = {m.lower() for m in _ARABIZI_DIGIT_WORD_RE.findall(text)}
    strong |= {m.lower() for m in _ARABIZI_STRONG_WORD_RE.findall(text)}
    supporting = {m.lower() for m in _ARABIZI_SUPPORTING_WORD_RE.findall(text)}
    return len(strong) >= 1 and len(strong | supporting) >= 2
UNCALIBRATED_LANGUAGE_REASON = "uncalibrated: language not determined"

logger = logging.getLogger(__name__)
router = APIRouter()


class AdapterUnavailable(RuntimeError):
    """Raised whenever the own-model service cannot score honestly.

    Callers must treat this as an error (HTTP 502/503) — never fall back to rules and
    never invent a `safe` verdict.
    """


class UncertainLanguageError(RuntimeError):
    """Raised when no supported calibrated language can be determined for unlabelled text."""

    def __init__(self, thresholds_sha256: str) -> None:
        super().__init__(UNCALIBRATED_LANGUAGE_REASON)
        self.thresholds_sha256 = thresholds_sha256


class OwnModelQaRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    text: str = Field(min_length=1, max_length=MAX_TEXT_CHARS)
    trace_id: UUID4
    lang: Literal["en", "ar", "fr", "id", "ms", "tr", "ur"] | None = None


class OwnModelQaResponse(BaseModel):
    """Drop-in superset of `StagingQaResponse` with digest, language, and uncertainty audit fields."""

    status: Literal["scored", "uncertain"] = "scored"
    reason: str | None = None
    flagged: bool
    severity: Literal["info", "warning", "critical"]
    categories: dict[str, float]
    flagged_categories: list[str]
    model: str
    region: str
    lang: str
    model_sha256: str
    thresholds_sha256: str
    trace_id: UUID4
    parts_read: int = 1
    parts_total: int = 1


@dataclass(frozen=True)
class ServingConfig:
    model_by_lang: dict[str, str]
    thresholds: dict[str, dict[str, float]]
    labels: tuple[str, ...]
    max_len: int
    activation: str
    sha256: str
    hybrid_second_look_langs: frozenset[str] = frozenset()
    labels_by_tag: Mapping[str, tuple[str, ...]] = field(default_factory=dict)

    @property
    def active_tags(self) -> tuple[str, ...]:
        return tuple(sorted(set(self.model_by_lang.values())))

    def languages_for_tag(self, tag: str) -> frozenset[str]:
        return frozenset(lang for lang, mapped in self.model_by_lang.items() if mapped == tag)

    def labels_for_tag(self, tag: str) -> tuple[str, ...]:
        return self.labels_by_tag.get(tag, self.labels)


@dataclass(frozen=True)
class LoadedModel:
    tag: str
    model_name: str
    model_sha256: str
    scorer: Callable[[str], Mapping[str, float]]
    # The same model may serve several languages, and each language has its own part size for long texts.
    scorer_for_lang: Callable[[str, str], Mapping[str, float]] | None = None

    def score(self, text: str, lang: str) -> Mapping[str, float]:
        return self.scorer_for_lang(text, lang) if self.scorer_for_lang else self.scorer(text)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify_labels(id2label: Mapping[str | int, str], labels: tuple[str, ...] = LABELS) -> None:
    try:
        ordered = [id2label[key] for key in sorted(id2label, key=lambda k: int(k))]
    except (TypeError, ValueError) as exc:
        raise AdapterUnavailable("checkpoint id2label keys must be integers") from exc
    if tuple(ordered) != labels:
        raise AdapterUnavailable(
            f"checkpoint labels do not match the serving config: expected {list(labels)}, found {ordered}"
        )


def manifest_of(model_dir: Path) -> dict[str, str]:
    model_dir = Path(model_dir)
    missing = [name for name in MANIFEST_FILES if not (model_dir / name).is_file()]
    if missing:
        raise AdapterUnavailable(f"checkpoint is missing {missing}")
    return {name: sha256_file(model_dir / name) for name in MANIFEST_FILES}


def verify_manifest(model_dir: Path, expected: Mapping[str, str]) -> dict[str, str]:
    missing_pins = [name for name in MANIFEST_FILES if name not in expected]
    if missing_pins:
        raise AdapterUnavailable(f"manifest does not pin {missing_pins}")
    actual = manifest_of(model_dir)
    mismatched = [name for name in MANIFEST_FILES if actual[name] != expected[name]]
    if mismatched:
        raise AdapterUnavailable(
            "checkpoint digests do not match the pin: "
            + ", ".join(f"{name} {actual[name]} != {expected[name]}" for name in mismatched)
        )
    return actual


def load_serving_config(
    path: Path = DEFAULT_SERVING_CONFIG_PATH,
    expected_sha256: str | None = SERVING_CONFIG_SHA256,
) -> ServingConfig:
    path = Path(path)
    if not path.is_file():
        raise AdapterUnavailable(f"serving config not found: {path.name}")
    raw_bytes = path.read_bytes().replace(b"\r\n", b"\n")
    actual_sha = hashlib.sha256(raw_bytes).hexdigest()
    if expected_sha256 is not None and actual_sha != expected_sha256:
        raise AdapterUnavailable(
            f"serving config digest mismatch for {path.name}: expected {expected_sha256}, found {actual_sha}"
        )
    try:
        raw = json.loads(raw_bytes.decode("utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise AdapterUnavailable(f"serving config is not readable JSON: {exc}") from exc
    if not isinstance(raw, dict):
        raise AdapterUnavailable("serving config must be a JSON object")

    labels = raw.get("labels")
    if (
        not isinstance(labels, list)
        or not all(isinstance(item, str) for item in labels)
        or tuple(labels) not in SUPPORTED_LABEL_SETS
    ):
        raise AdapterUnavailable("serving config labels must be a supported label set")
    default_labels = tuple(labels)
    activation = raw.get("activation")
    if activation != "sigmoid":
        raise AdapterUnavailable("serving config activation must be 'sigmoid'")
    max_len = raw.get("max_len")
    if isinstance(max_len, bool) or not isinstance(max_len, int) or not 16 <= max_len <= 512:
        raise AdapterUnavailable("serving config max_len must be an integer in [16, 512]")

    model_by_lang_raw = raw.get("model_by_lang")
    thresholds_raw = raw.get("thresholds")
    if not isinstance(model_by_lang_raw, dict) or not model_by_lang_raw:
        raise AdapterUnavailable("serving config model_by_lang must be a non-empty map")
    if not isinstance(thresholds_raw, dict) or not thresholds_raw:
        raise AdapterUnavailable("serving config thresholds must be a non-empty map")

    model_by_lang: dict[str, str] = {}
    for lang, tag in model_by_lang_raw.items():
        if not isinstance(lang, str) or tag not in SUPPORTED_MODEL_TAGS:
            raise AdapterUnavailable(f"unsupported model tag for language {lang!r}")
        model_by_lang[lang] = tag

    labels_by_tag_raw = raw.get("labels_by_tag", {})
    if not isinstance(labels_by_tag_raw, dict):
        raise AdapterUnavailable("serving config labels_by_tag must be a map")
    labels_by_tag: dict[str, tuple[str, ...]] = {}
    for tag, tag_labels in labels_by_tag_raw.items():
        if tag not in model_by_lang.values():
            raise AdapterUnavailable(f"serving config labels_by_tag names unused model tag {tag!r}")
        if (
            not isinstance(tag_labels, list)
            or not all(isinstance(item, str) for item in tag_labels)
            or tuple(tag_labels) not in SUPPORTED_LABEL_SETS
        ):
            raise AdapterUnavailable(f"serving config labels_by_tag for {tag!r} is not a supported label set")
        labels_by_tag[tag] = tuple(tag_labels)

    thresholds: dict[str, dict[str, float]] = {}
    for lang, mapping in thresholds_raw.items():
        if not isinstance(mapping, dict):
            raise AdapterUnavailable(f"thresholds for {lang!r} must be a map")
        lang_labels = labels_by_tag.get(model_by_lang.get(lang, ""), default_labels)
        if set(mapping) != set(lang_labels):
            raise AdapterUnavailable(f"thresholds for {lang!r} must name exactly {list(lang_labels)}")
        resolved: dict[str, float] = {}
        for label in lang_labels:
            value = mapping[label]
            if isinstance(value, bool) or not isinstance(value, (int, float)):
                raise AdapterUnavailable(f"threshold for {lang}/{label} is not numeric")
            fval = float(value)
            if not math.isfinite(fval) or not 0.0 <= fval <= 1.0:
                raise AdapterUnavailable(f"threshold for {lang}/{label} is outside [0, 1]")
            resolved[label] = fval
        thresholds[str(lang)] = resolved

    if set(model_by_lang) != set(thresholds):
        raise AdapterUnavailable("serving config model_by_lang and thresholds languages do not match")

    hybrid_raw = raw.get("hybrid_second_look_langs")
    hybrid_second_look_langs: frozenset[str] = frozenset()
    if hybrid_raw is not None:
        if (
            not isinstance(hybrid_raw, list)
            or not all(isinstance(lang, str) for lang in hybrid_raw)
            or len(set(hybrid_raw)) != len(hybrid_raw)
            or any(lang not in model_by_lang for lang in hybrid_raw)
        ):
            raise AdapterUnavailable("serving config hybrid_second_look_langs must list unique supported languages")
        hybrid_second_look_langs = frozenset(hybrid_raw)

    return ServingConfig(
        model_by_lang=model_by_lang,
        thresholds=thresholds,
        labels=default_labels,
        max_len=max_len,
        activation=activation,
        sha256=actual_sha,
        hybrid_second_look_langs=hybrid_second_look_langs,
        labels_by_tag=labels_by_tag,
    )


def detect_language(text: str) -> str | None:
    """Deterministic lightweight router when caller omits `lang`.

    Routes Arabic (`ar`) and French (`fr`) to `v9b`; Urdu Nastaliq (`ur`), Turkish (`tr`),
    Indonesian (`id`), Malay (`ms`), and English (`en`) to `v9`. Arabizi (Arabic in Latin letters,
    #1437) routes to `ar`, and short English abuse with no function words routes to `en`.
    Returns `None` when the language cannot be determined reliably (ambiguous short Latin
    text or un-disambiguated shared Indonesian/Malay words), so the caller can return an
    explicit `"uncalibrated: language not determined"` outcome instead of borrowing
    another language's thresholds.
    """
    if _ARABIC_SCRIPT_RE.search(text):
        if _URDU_ONLY_RE.search(text):
            return "ur"
        return "ar"
    if _TURKISH_DIACRITIC_RE.search(text):
        return "tr"
    counted = _by_grammar_words(text)
    if counted == "id/ms":
        return None  # osra-security#72: never guess between the two; `score` takes the strictest Latin cut-offs
    if counted is not None:
        return counted
    if _TURKISH_WORD_RE.search(text):
        return "tr"
    if _FRENCH_DIACRITIC_RE.search(text) or _FRENCH_WORD_RE.search(text):
        return "fr"
    id_hits = len(_INDONESIAN_DISTINCTIVE_RE.findall(text))
    ms_hits = len(_MALAY_DISTINCTIVE_RE.findall(text))
    if id_hits > ms_hits:
        return "id"
    if ms_hits > id_hits:
        return "ms"
    if id_hits > 0 and ms_hits > 0:
        return None
    if _ENGLISH_WORD_RE.search(text):
        return "en"
    if _LATIN_LETTERS_RE.search(text) and _looks_like_arabizi(text):
        return "ar"
    if _ENGLISH_ABUSE_RE.search(text):
        return "en"
    return None


LATIN_FALLBACK_LANGS = ("en", "id", "ms")


def _has_latin_letter(text: str) -> bool:
    """True when the text holds an actual Latin letter (Codex on #1429: a code-point range also
    catches signs such as the multiplication and division signs)."""
    return any(ch.isalpha() and unicodedata.name(ch, "").startswith("LATIN ") for ch in text)


def strict_latin_fallback(cfg) -> tuple[str, dict[str, float]] | None:
    """Route undetermined Latin text to `en`'s model with the strictest per-category cut-off.

    The returned language is the ROUTING language (whose model and receipt checks apply), not a
    detection result; each use is logged as `own model language fallback reason=language_not_determined`.

    Only Latin languages served by the same model tag as `en` contribute, so a cut-off is never
    applied to a model it was not calibrated for. Returns None when `en` is not served.
    """
    if "en" not in cfg.model_by_lang or "en" not in cfg.thresholds:
        return None
    tag = cfg.model_by_lang["en"]
    langs = [lang for lang in LATIN_FALLBACK_LANGS
             if cfg.model_by_lang.get(lang) == tag and lang in cfg.thresholds]
    # Same tag, same label set, so `en` names every class the others have.
    return "en", {label: max(float(cfg.thresholds[lang][label]) for lang in langs) for label in cfg.thresholds["en"]}


def validate_probs(raw_probs: Mapping[str, float], labels: tuple[str, ...] = LABELS) -> dict[str, float]:
    """Validate that scorer output covers exactly `labels` with finite probabilities in [0, 1]."""
    if not isinstance(raw_probs, Mapping):
        raise AdapterUnavailable(f"scorer returned {type(raw_probs).__name__}, expected mapping")
    if set(raw_probs) != set(labels):
        raise AdapterUnavailable("scorer probabilities do not cover the model's labels")
    cleaned: dict[str, float] = {}
    for label in labels:
        value = raw_probs[label]
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise AdapterUnavailable(f"score for {label} is not numeric")
        score = float(value)
        if not math.isfinite(score) or not 0.0 <= score <= 1.0:
            raise AdapterUnavailable(f"score for {label} is outside [0, 1]")
        cleaned[label] = score
    return cleaned


def apply_thresholds(
    probs: Mapping[str, float], thresholds: Mapping[str, float], labels: tuple[str, ...] = LABELS
) -> tuple[str, ...]:
    cleaned = validate_probs(probs, labels)
    if set(thresholds) != set(labels):
        raise AdapterUnavailable("thresholds do not cover the model's labels")
    return tuple(label for label in labels if cleaned[label] >= float(thresholds[label]))


def severity_for_flagged(probs: Mapping[str, float], flagged: Sequence[str]) -> Literal["info", "warning", "critical"]:
    if not flagged:
        return "info"
    if any(
        float(probs[label]) >= CRITICAL_SEVERITY_THRESHOLD for label in flagged if label not in WARNING_ONLY_LABELS
    ):
        return "critical"
    return "warning"


def _safe_extract_tar_gz(archive_path: Path, dest_dir: Path) -> None:
    """Extract a model archive safely: no path traversal, no symlinks, no special files."""
    dest_root = dest_dir.resolve()
    dest_root.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive_path, "r:gz") as tar:
        members = tar.getmembers()
        for member in members:
            if member.issym() or member.islnk() or member.isdev() or member.isfifo():
                raise AdapterUnavailable("model archive contains unsupported link or special file")
            member_path = Path(member.name)
            if member_path.is_absolute() or ".." in member_path.parts:
                raise AdapterUnavailable("model archive contains unsafe path traversal")
            target = (dest_root / member_path).resolve()
            if target != dest_root and dest_root not in target.parents:
                raise AdapterUnavailable("model archive member escapes destination directory")
        for member in members:
            target = (dest_root / member.name).resolve()
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True)
            elif member.isfile():
                target.parent.mkdir(parents=True, exist_ok=True)
                extracted = tar.extractfile(member)
                if extracted is None:
                    raise AdapterUnavailable("model archive member could not be read")
                with extracted, open(target, "wb") as out:
                    shutil.copyfileobj(extracted, out)


def _locate_checkpoint_root(root: Path) -> Path:
    """Find the directory containing MANIFEST_FILES (either root itself or one nested dir)."""
    if all((root / name).is_file() for name in MANIFEST_FILES):
        return root
    for child in sorted(root.iterdir()):
        if child.is_dir() and all((child / name).is_file() for name in MANIFEST_FILES):
            return child
    raise AdapterUnavailable("extracted archive does not contain the verified six checkpoint files")


def ensure_model_dir(
    tag: str,
    *,
    local_dir: str | None = None,
    s3_bucket: str | None = None,
    s3_key: str | None = None,
    archive_sha256: str | None = None,
    cache_dir: str | None = None,
    s3_region: str = REGION_DEFAULT,
    s3_client=None,
) -> Path:
    """Resolve a model directory from local disk or server-side S3 download with pinned SHA-256."""
    if local_dir:
        path = Path(local_dir)
        manifest_of(path)
        return path

    if not s3_bucket or not s3_key:
        raise AdapterUnavailable(f"no local directory or S3 source configured for model {tag}")
    if not archive_sha256 or not re.fullmatch(r"[0-9a-f]{64}", archive_sha256):
        raise AdapterUnavailable(f"pinned archive SHA-256 is required for S3 model {tag}")

    base_cache = Path(cache_dir or (Path(tempfile.gettempdir()) / "osra-own-models"))
    target_dir = base_cache / tag / archive_sha256[:16]
    marker = target_dir / ".verified_archive_sha256"
    if marker.is_file() and marker.read_text(encoding="utf-8").strip() == archive_sha256:
        return _locate_checkpoint_root(target_dir)

    base_cache.mkdir(parents=True, exist_ok=True)
    tmp_dir = Path(tempfile.mkdtemp(prefix=f"osra-{tag}-", dir=str(base_cache)))
    try:
        archive_path = tmp_dir / "model.tar.gz"
        client = s3_client
        if client is None:
            import boto3
            from botocore.config import Config

            client = boto3.Session().client(
                "s3",
                region_name=s3_region,
                verify=True,
                config=Config(retries={"total_max_attempts": 3, "mode": "standard"}),
            )
        client.download_file(s3_bucket, s3_key, str(archive_path))
        actual_sha = sha256_file(archive_path)
        if actual_sha != archive_sha256:
            raise AdapterUnavailable(
                f"S3 archive digest mismatch for {tag}: expected {archive_sha256}, found {actual_sha}"
            )
        extract_dir = tmp_dir / "unpacked"
        _safe_extract_tar_gz(archive_path, extract_dir)
        ckpt_dir = _locate_checkpoint_root(extract_dir)
        archive_path.unlink(missing_ok=True)
        if target_dir.exists():
            shutil.rmtree(target_dir)
        target_dir.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(ckpt_dir), str(target_dir))
        marker.write_text(archive_sha256, encoding="utf-8")
        return target_dir
    except AdapterUnavailable:
        raise
    except Exception as exc:
        raise AdapterUnavailable(f"failed to fetch model {tag} from S3: {type(exc).__name__}") from exc
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


# A model reads at most `max_len` word pieces at once and gives one score for all of them. So a text is read twice: its
# start in one go, as before, and then line by line, newest first, because a chat screen shows its newest message last.
# Neighbouring short lines share a part, up to the language's part size; without an entry a part is as long as the model
# allows. The sizes were measured, one language at a time: change one only with a new measurement.
# A single line longer than the model's limit is cut into full parts that overlap by PART_OVERLAP, so a sentence cut by
# one is whole in the next. MAX_PIECES and the time budget bound the time one text takes: an answer after the timeout is
# no answer at all.
PART_PIECES: Mapping[str, int] = {"ar": 64, "en": 64, "id": 64, "ms": 40}
PART_OVERLAP = 32
# How many sentences a part may hold at most, one language at a time. Without an entry a text is cut at its line breaks
# only, so a long SMS written in one go is read as one. Empty until it is measured: more parts also flag more calm texts.
PART_SENTENCES: Mapping[str, int] = {}
MAX_PIECES = 2_048
BATCH_PIECES = 256
PARTS_TIME_SHARE = 0.5


class PartScores(dict[str, float]):
    """The highest score per category over all parts read, and how much of the text that covers."""

    def __init__(self, scores: Mapping[str, float], *, parts_read: int, parts_total: int) -> None:
        super().__init__(scores)
        self.parts_read = parts_read
        self.parts_total = parts_total


def _windows(line: Sequence[int], room: int) -> list[list[int]]:
    """A line in parts of at most `room`, in text order. The last one is full, never a few pieces without context."""
    if len(line) <= room:
        return [list(line)]
    starts = [*range(0, len(line) - room, max(1, room - PART_OVERLAP)), len(line) - room]
    return [list(line[start:start + room]) for start in starts]


def part_size(lang: str | None, room: int) -> int:
    return min(PART_PIECES.get(lang or "", room), room)


# A run of end marks, with the quotes or brackets that close after it and the space that follows. Possessive, so an
# endless row of dots is walked through once.
_SENTENCE_MARKS_RE = re.compile(r"(?P<marks>[.!?\u2026\u061f\u06d4]++)[\"'\u201d\u2019\u00bb)\]]*+(?P<space>\s*+)")
# These two end a sentence even without a space after them. The others also stand inside numbers and web addresses.
_ALWAYS_AN_END = frozenset("\u061f\u06d4")
_LAST_WORD_RE = re.compile(r"[^\s(\[\"'\u201c\u2018\u00ab]+$")
_LETTERS_WITH_DOTS_RE = re.compile(r"(?:[^\W\d_]\.)*[^\W\d_]")
_SHORT_BEFORE_A_NAME = frozenset(
    "mr mrs ms dr prof st mt ust doç av sn mah cad sok bpk tn ny hj en pn jl jln gg kec kab".split()
)
_SHORT_BEFORE_A_NUMBER = frozenset("no nr tel tél telp ext apt art rs rp".split())
_LONGEST_WORD_LOOKED_AT = 24


def _is_abbreviation(before: str, after: str) -> bool:
    """Whether the full stop between the two belongs to the word before it and not to the end of a sentence."""
    found = _LAST_WORD_RE.search(before)
    word = found.group().casefold() if found else ""
    if word.isdigit():
        return after.islower()  # Turkish "5. sınıf", the fifth class
    if word in _SHORT_BEFORE_A_NUMBER:
        return after.isdigit()
    return word in _SHORT_BEFORE_A_NAME or _LETTERS_WITH_DOTS_RE.fullmatch(word) is not None


def split_sentences(line: str) -> list[str]:
    """The sentences of one line. Nothing is dropped: put together again they are the line.

    When in doubt it does not cut, and a line without end marks stays whole.
    """
    sentences: list[str] = []
    start = 0
    for found in _SENTENCE_MARKS_RE.finditer(line):
        end = found.end()
        if end == len(line):
            break
        if not found["space"] and _ALWAYS_AN_END.isdisjoint(found["marks"]):
            continue
        before = line[max(start, found.start() - _LONGEST_WORD_LOOKED_AT):found.start()]
        if found["marks"] == "." and _is_abbreviation(before, line[end]):
            continue
        sentences.append(line[start:end])
        start = end
    return [*sentences, line[start:]]


def part_sentences(lang: str | None) -> int | None:
    return PART_SENTENCES.get(lang or "")


def text_lines(text: str, sentences: int | None) -> list[str]:
    """What must not be cut unless it is too long to read: a line, or a sentence where the language asks for it."""
    lines = text.splitlines()
    return lines if sentences is None else [sentence for line in lines for sentence in split_sentences(line)]


def split_parts(
    whole: Sequence[int], lines: Sequence[Sequence[int]], room: int, size: int, most: int | None = None
) -> list[list[int]]:
    """The parts to read, the most important first: the start of `whole`, then its `lines` from the newest backwards.

    Short lines are put together up to `size` pieces, and up to `most` lines if it is given; `room` is what the model can
    read at once.
    """
    first = list(whole[:room])
    parts: list[list[int]] = []
    group: list[int] = []
    together = 0
    for line in reversed(lines):
        if not line:
            continue
        if group and (len(group) + len(line) > size or together == most):
            parts.append(group)
            group = []
            together = 0
        if len(line) > room:
            parts.extend(reversed(_windows(line, room)))
        else:
            group = [*line, *group]
            together += 1
    if group:
        parts.append(group)
    return [first, *(part for part in parts if part != first)]


def text_parts(text: str, lang: str | None, pieces: Callable[[str], list[int]], room: int) -> list[list[int]]:
    sentences = part_sentences(lang)
    lines = [pieces(line) for line in text_lines(text, sentences)]
    return split_parts(pieces(text), lines, room, part_size(lang, room), sentences)


def score_in_parts(
    parts: Sequence[list[int]],
    run_batch: Callable[[list[list[int]]], list[list[float]]],
    *,
    labels: tuple[str, ...] = LABELS,
    budget_seconds: float = math.inf,
    clock: Callable[[], float] = time.monotonic,
) -> PartScores:
    """Score the parts and keep the highest score per category, as if each part were a message of its own.

    Another batch starts only when one as slow as the slowest so far still fits the budget. The first always runs, and it
    always holds the first two parts, the start of the text and its newest end, however long a part may be.
    """
    rows: list[list[float]] = []
    started = clock()
    now = started
    slowest = 0.0
    read = 0
    pieces = 0
    while read < len(parts) and (read == 0 or now - started + slowest <= budget_seconds):
        batch = [parts[read]]
        for part in parts[read + 1:]:
            # Every row of a batch is as long as its longest one.
            full = max(len(part), *map(len, batch)) * (len(batch) + 1) > BATCH_PIECES
            if full and (read or len(batch) > 1):
                break
            batch.append(part)
        pieces += sum(map(len, batch))
        if read and pieces > MAX_PIECES:
            break
        rows.extend(run_batch(batch))
        read += len(batch)
        before, now = now, clock()
        slowest = max(slowest, now - before)
    if len(rows) != read or any(len(row) != len(labels) for row in rows):
        raise AdapterUnavailable("model returned unexpected logit shape")
    # Each part is checked on its own: max() could hide a NaN.
    scored = [validate_probs(dict(zip(labels, row)), labels) for row in rows]
    return PartScores(
        {label: max(part[label] for part in scored) for label in labels}, parts_read=read, parts_total=len(parts)
    )


def load_hf_cpu_model(
    tag: str,
    model_dir: Path,
    *,
    max_len: int = 128,
    labels: tuple[str, ...] = LABELS,
    expected_manifest: Mapping[str, str] | None = None,
    cpu_threads: int = 2,
) -> LoadedModel:
    """Load an XLMRoberta multi-label checkpoint on CPU with strict manifest and label checks."""
    model_dir = Path(model_dir)
    if expected_manifest is not None:
        actual_manifest = verify_manifest(model_dir, expected_manifest)
    else:
        actual_manifest = manifest_of(model_dir)

    config_path = model_dir / "config.json"
    try:
        config = json.loads(config_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise AdapterUnavailable(f"config.json is not readable JSON: {exc}") from exc
    id2label = config.get("id2label")
    if not isinstance(id2label, dict) or not id2label:
        raise AdapterUnavailable("config.json carries no id2label map")
    verify_labels(id2label, labels)

    try:
        import torch
        from transformers import AutoModelForSequenceClassification, AutoTokenizer
    except ImportError as exc:
        raise AdapterUnavailable(f"CPU inference runtime not installed: {exc}") from exc

    try:
        if cpu_threads > 0:
            torch.set_num_threads(cpu_threads)
        tokenizer = AutoTokenizer.from_pretrained(str(model_dir), local_files_only=True)
        model = AutoModelForSequenceClassification.from_pretrained(
            str(model_dir), local_files_only=True
        )
        model.eval()
    except Exception as exc:
        raise AdapterUnavailable(f"checkpoint {tag} did not load: {type(exc).__name__}") from exc

    room = max_len - tokenizer.num_special_tokens_to_add(pair=False)

    def _score(text: str, lang: str | None = None) -> PartScores:
        def run_batch(parts: list[list[int]]) -> list[list[float]]:
            rows = [tokenizer.build_inputs_with_special_tokens(part) for part in parts]
            longest = max(map(len, rows))
            # Shorter parts are filled up at the end, and the mask keeps the filling out of the result.
            input_ids = torch.tensor(
                [row + [tokenizer.pad_token_id] * (longest - len(row)) for row in rows], dtype=torch.long
            )
            mask = torch.tensor([[1] * len(row) + [0] * (longest - len(row)) for row in rows], dtype=torch.long)
            with torch.no_grad():
                logits = model(input_ids=input_ids, attention_mask=mask).logits
            return torch.sigmoid(logits).cpu().tolist()

        def pieces(piece_text: str) -> list[int]:
            return tokenizer(piece_text, add_special_tokens=False, truncation=False)["input_ids"]

        parts = text_parts(text, lang, pieces, room)
        budget = effective_inference_timeout_seconds() * PARTS_TIME_SHARE
        return score_in_parts(parts, run_batch, labels=labels, budget_seconds=budget)

    return LoadedModel(
        tag=tag,
        model_name=f"osra-own-{tag}",
        model_sha256=actual_manifest["model.safetensors"],
        scorer=_score,
        scorer_for_lang=_score,
    )


class OwnModelRegistry:
    """Thread-safe holder for the serving config and the loaded `v9b` / `v9` CPU models."""

    def __init__(
        self,
        *,
        config: ServingConfig | None = None,
        models: Mapping[str, LoadedModel] | None = None,
    ) -> None:
        self._lock = threading.Lock()
        self._config = config
        self._models: dict[str, LoadedModel] = dict(models or {})

    def get_config(self) -> ServingConfig:
        with self._lock:
            if self._config is None:
                raw_cfg_path = os.environ.get("OSRA_OWN_MODEL_SERVING_CONFIG")
                if raw_cfg_path:
                    cfg_path = Path(raw_cfg_path)
                    if not cfg_path.is_absolute() and not cfg_path.is_file():
                        cfg_path = Path(__file__).resolve().parent / cfg_path
                else:
                    cfg_path = DEFAULT_SERVING_CONFIG_PATH
                expected_sha = os.environ.get("OSRA_OWN_MODEL_SERVING_CONFIG_SHA256", SERVING_CONFIG_SHA256)
                if raw_cfg_path and not expected_sha:
                    raise AdapterUnavailable(
                        "pinned OSRA_OWN_MODEL_SERVING_CONFIG_SHA256 is required for custom serving config"
                    )
                self._config = load_serving_config(cfg_path, expected_sha256=expected_sha or None)
            return self._config

    def get_model(self, tag: str) -> LoadedModel:
        with self._lock:
            if tag in self._models:
                return self._models[tag]
        cfg = self.get_config()
        upper = tag.upper()
        local_dir = os.environ.get(f"OSRA_OWN_MODEL_{upper}_DIR")
        s3_bucket = os.environ.get("OSRA_OWN_MODEL_S3_BUCKET")
        s3_key = os.environ.get(f"OSRA_OWN_MODEL_{upper}_S3_KEY")
        archive_sha = os.environ.get(f"OSRA_OWN_MODEL_{upper}_ARCHIVE_SHA256")
        cache_dir = os.environ.get("OSRA_OWN_MODEL_CACHE_DIR")
        s3_region = os.environ.get("OSRA_OWN_MODEL_REGION", REGION_DEFAULT)
        manifest_raw = os.environ.get(f"OSRA_OWN_MODEL_{upper}_MANIFEST_JSON")
        expected_manifest = None
        if manifest_raw:
            try:
                expected_manifest = json.loads(manifest_raw)
            except json.JSONDecodeError as exc:
                raise AdapterUnavailable(f"invalid manifest JSON for {tag}") from exc
        threads_raw = os.environ.get("OSRA_OWN_MODEL_CPU_THREADS", "2")
        try:
            cpu_threads = int(threads_raw)
        except ValueError:
            cpu_threads = 2

        model_dir = ensure_model_dir(
            tag,
            local_dir=local_dir,
            s3_bucket=s3_bucket,
            s3_key=s3_key,
            archive_sha256=archive_sha,
            cache_dir=cache_dir,
            s3_region=s3_region,
        )
        loaded = load_hf_cpu_model(
            tag,
            model_dir,
            max_len=cfg.max_len,
            labels=cfg.labels_for_tag(tag),
            expected_manifest=expected_manifest,
            cpu_threads=cpu_threads,
        )
        with self._lock:
            self._models[tag] = loaded
        return loaded

    def score(self, text: str, lang: str | None = None) -> tuple[str, LoadedModel, dict[str, float], tuple[str, ...], str]:
        if not isinstance(text, str) or not text.strip():
            raise AdapterUnavailable("no text to score")
        cfg = self.get_config()
        resolved_lang = lang if lang is not None else detect_language(text)
        thresholds = None
        if resolved_lang is None:
            # Karim 30 Nov "never drop": undetermined Latin text (slang, Arabizi, short lines) is still
            # scored. osra-security#72 still holds: it never borrows a lower cut-off, it takes the
            # strictest cut-off per category across the Latin languages served by the same model.
            # Codex on #1429: only Latin-letter text falls back. Digits-only, emoji-only and other
            # scripts (e.g. Cyrillic) keep the explicit uncertain result.
            fallback = strict_latin_fallback(cfg) if _has_latin_letter(text) else None
            if fallback is None:
                raise UncertainLanguageError(cfg.sha256)
            resolved_lang, thresholds = fallback
            logger.info("own model language fallback reason=language_not_determined lang=%s strict=1", resolved_lang)
        if resolved_lang not in cfg.model_by_lang or resolved_lang not in cfg.thresholds:
            raise AdapterUnavailable(f"unsupported language {resolved_lang!r}")
        tag = cfg.model_by_lang[resolved_lang]
        loaded = self.get_model(tag)
        try:
            raw_probs = loaded.score(text, resolved_lang)
        except AdapterUnavailable:
            raise
        except Exception as exc:
            raise AdapterUnavailable(f"scoring failed: {type(exc).__name__}") from exc
        labels = cfg.labels_for_tag(tag)
        probs = PartScores(
            validate_probs(raw_probs, labels),
            parts_read=getattr(raw_probs, "parts_read", 1),
            parts_total=getattr(raw_probs, "parts_total", 1),
        )
        if probs.parts_read < probs.parts_total:
            logger.warning("own model read part of a message parts_read=%d parts_total=%d", probs.parts_read, probs.parts_total)
        flagged = apply_thresholds(probs, thresholds or cfg.thresholds[resolved_lang], labels)
        return resolved_lang, loaded, probs, flagged, cfg.sha256

    def loaded_summary(self) -> dict[str, str]:
        with self._lock:
            return {tag: model.model_sha256 for tag, model in self._models.items()}

    def preload_models(self, tags: Sequence[str]) -> dict[str, str]:
        """Eagerly load and verify each requested model tag into resident memory."""
        for tag in tags:
            self.get_model(tag)
        return self.loaded_summary()

    def clear(self) -> None:
        with self._lock:
            self._config = None
            self._models.clear()


_registry = OwnModelRegistry()


def get_registry() -> OwnModelRegistry:
    return _registry


def required_preload_tags(env: Mapping[str, str] | None = None) -> tuple[str, ...]:
    source = os.environ if env is None else env
    raw = (source.get("OSRA_OWN_MODEL_PRELOAD_TAGS") or "").strip()
    if not raw:
        return ()
    return tuple(tag.strip() for tag in raw.split(",") if tag.strip())


def warmup_own_models_from_env() -> dict[str, str]:
    """Startup warm-up hook: preloads configured tags in staging when own-model is enabled."""
    if (
        os.environ.get("OSRA_DEPLOYMENT_SCOPE") != "staging"
        or os.environ.get("OSRA_STAGING_QA_OWN_MODEL_ENABLED") != "1"
    ):
        return {}
    tags = required_preload_tags()
    if not tags:
        return {}
    return get_registry().preload_models(tags)


def _own_model_approval(*, in_process: bool) -> tuple[datetime | None, set[str] | None]:
    """Keep the fixture gate for legacy calls and allow consented traffic through the collector."""
    enabled = (
        os.environ.get("OSRA_STAGING_QA_OWN_MODEL_ENABLED") == "1"
        or os.environ.get("OSRA_STAGING_QA_ANALYZER_ENABLED") == "1"
    )
    if os.environ.get("OSRA_DEPLOYMENT_SCOPE") != "staging" or not enabled:
        raise HTTPException(status_code=404, detail="not_found")
    if consented_staging_scoring(APPROVED_PROMPT_SHA256):
        if not in_process:
            raise HTTPException(status_code=404, detail="not_found")
        return None, None
    try:
        expires_at = datetime.fromisoformat(os.environ.get("OSRA_STAGING_QA_EXPIRES_AT", ""))
    except ValueError:
        raise HTTPException(status_code=404, detail="not_found") from None
    now = datetime.now(timezone.utc)
    allow_pair_text = os.environ.get("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "0")
    if (
        expires_at.utcoffset() != timedelta(0)
        or not now < expires_at <= now + MAX_APPROVAL_WINDOW
        or allow_pair_text not in ("0", "1")
    ):
        raise HTTPException(status_code=404, detail="not_found")
    if allow_pair_text == "1":
        return expires_at, None
    entries = os.environ.get("OSRA_STAGING_QA_FIXTURE_SHA256", "").split(",")
    digests = {entry.strip() for entry in entries}
    if len(entries) > 8 or not all(re.fullmatch(r"[0-9a-f]{64}", digest) for digest in digests):
        raise HTTPException(status_code=404, detail="not_found")
    return expires_at, digests


@router.get("/health/own-model", include_in_schema=False)
def health_own_model() -> dict:
    if os.environ.get("OSRA_DEPLOYMENT_SCOPE") != "staging":
        raise HTTPException(status_code=404, detail="not_found")
    try:
        cfg = get_registry().get_config()
    except AdapterUnavailable:
        raise HTTPException(status_code=503, detail="model_unavailable") from None
    loaded = get_registry().loaded_summary()
    required = required_preload_tags()
    if required and not all(tag in loaded for tag in required):
        raise HTTPException(status_code=503, detail="model_not_ready")
    payload = {
        "ok": True,
        "thresholds_sha256": cfg.sha256,
        "languages": sorted(cfg.model_by_lang),
        "loaded_models": loaded,
    }
    if cfg.hybrid_second_look_langs:
        payload["hybrid_second_look_langs"] = sorted(cfg.hybrid_second_look_langs)
    return payload


def effective_inference_timeout_seconds(env: Mapping[str, str] | None = None) -> float:
    """Resolve the per-call CPU timeout, capped at the approved ceiling (8 s staging own-model, 5 s default).

    Shorter overrides are preserved; longer overrides are clamped to the ceiling.
    Approval expiry always takes precedence over this timeout (`analyze_staging_qa_own`).
    """
    source = os.environ if env is None else env
    ceiling = (
        STAGING_OWN_MODEL_INFERENCE_TIMEOUT_SECONDS
        if (
            source.get("OSRA_DEPLOYMENT_SCOPE") == "staging"
            and source.get("OSRA_STAGING_QA_OWN_MODEL_ENABLED") == "1"
        )
        else DEFAULT_INFERENCE_TIMEOUT_SECONDS
    )
    raw = source.get("OSRA_OWN_MODEL_TIMEOUT_SECONDS")
    if raw:
        try:
            parsed = float(raw)
            if math.isfinite(parsed) and parsed > 0:
                return min(parsed, ceiling)
        except ValueError:
            pass
    return ceiling


@router.post("/analyze/staging-qa/own", response_model=OwnModelQaResponse, include_in_schema=False)
async def analyze_staging_qa_own(request: Request) -> OwnModelQaResponse:
    expires_at, digests = _own_model_approval(in_process=is_in_process_cpu_call(request.scope))
    body = bytearray()
    async for chunk in request.stream():
        if len(body) + len(chunk) > MAX_REQUEST_BYTES:
            raise HTTPException(status_code=413, detail="request_too_large")
        body.extend(chunk)
    try:
        data = OwnModelQaRequest.model_validate_json(body)
        text_bytes = data.text.encode("utf-8")
    except (ValidationError, UnicodeEncodeError):
        raise HTTPException(status_code=422, detail="invalid_request") from None
    if not data.text.strip():
        raise HTTPException(status_code=422, detail="invalid_request")
    if digests is not None and hashlib.sha256(text_bytes).hexdigest() not in digests:
        raise HTTPException(status_code=403, detail="fixture_not_approved")

    trace_id = str(data.trace_id)
    region = os.environ.get("OSRA_OWN_MODEL_REGION", REGION_DEFAULT)
    timeout_seconds = effective_inference_timeout_seconds()
    if expires_at is not None:
        remaining_approval = (expires_at - datetime.now(timezone.utc)).total_seconds()
        timeout_seconds = min(timeout_seconds, remaining_approval)

    started = monotonic()
    try:
        if timeout_seconds <= 0:
            raise TimeoutError("staging QA approval expired")
        resolved_lang, loaded, probs, flagged, thresholds_sha = await asyncio.wait_for(
            asyncio.to_thread(get_registry().score, data.text, data.lang),
            timeout=timeout_seconds,
        )
        if expires_at is not None and datetime.now(timezone.utc) >= expires_at:
            raise TimeoutError("staging QA approval expired")
    except UncertainLanguageError as exc:
        logger.info(
            "staging QA own model uncertain count=1 reason=language_not_determined trace_id=%s region=%s latency_ms=%d",
            trace_id,
            region,
            (monotonic() - started) * 1000,
        )
        return OwnModelQaResponse(
            status="uncertain",
            reason=UNCALIBRATED_LANGUAGE_REASON,
            flagged=False,
            severity="info",
            categories={},
            flagged_categories=[],
            model="uncalibrated",
            region=region,
            lang="unknown",
            model_sha256="",
            thresholds_sha256=exc.thresholds_sha256,
            trace_id=data.trace_id,
        )
    except TimeoutError:
        logger.warning(
            "staging QA own model timeout count=1 trace_id=%s region=%s latency_ms=%d",
            trace_id,
            region,
            (monotonic() - started) * 1000,
        )
        raise HTTPException(status_code=502, detail="model_unavailable") from None
    except Exception:
        logger.warning(
            "staging QA own model unavailable trace_id=%s region=%s latency_ms=%d",
            trace_id,
            region,
            (monotonic() - started) * 1000,
        )
        raise HTTPException(status_code=502, detail="model_unavailable") from None

    top_harmful = max(probs.values())
    categories = {label: round(score, 6) for label, score in probs.items()}
    categories["safe"] = round(max(0.0, 1.0 - top_harmful), 6)
    severity = severity_for_flagged(probs, flagged)
    logger.info(
        "staging QA own model completed trace_id=%s model=%s lang=%s region=%s latency_ms=%d",
        trace_id,
        loaded.model_name,
        resolved_lang,
        region,
        (monotonic() - started) * 1000,
    )
    return OwnModelQaResponse(
        flagged=bool(flagged),
        severity=severity,
        categories=categories,
        flagged_categories=list(flagged),
        model=loaded.model_name,
        region=region,
        lang=resolved_lang,
        model_sha256=loaded.model_sha256,
        thresholds_sha256=thresholds_sha,
        trace_id=data.trace_id,
        parts_read=probs.parts_read,
        parts_total=probs.parts_total,
    )


def create_standalone_app() -> FastAPI:
    """Standalone FastAPI app when deployed as a dedicated own-model CPU container."""
    standalone = FastAPI(title="OSRA Own-Model CPU Service", version="0.1.0")
    standalone.include_router(router)
    standalone.add_api_route("/health", health_own_model, methods=["GET"], include_in_schema=False)
    standalone.add_api_route(
        "/analyze/staging-qa",
        analyze_staging_qa_own,
        methods=["POST"],
        response_model=OwnModelQaResponse,
        include_in_schema=False,
    )
    return standalone


own_model_app = create_standalone_app()
