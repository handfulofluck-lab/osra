"""A long SMS without line breaks can also be read sentence by sentence. Off until it is measured."""

import time

import pytest

import own_model_service
from own_model_service import PART_SENTENCES, part_sentences, split_parts, split_sentences, text_lines, text_parts

ROOM = 126


def cut(text):
    sentences = split_sentences(text)
    assert "".join(sentences) == text  # Mutant: drop a space, a quote or a tail that the model should see.
    return [sentence.strip() for sentence in sentences]


def test_it_is_off_for_every_language():
    # Mutant: switch it on before the measurement.
    assert PART_SENTENCES == {}
    assert all(part_sentences(lang) is None for lang in ("ar", "en", "fr", "id", "ms", "tr", "ur", None))


def test_off_means_line_breaks_only():
    text = "One. Two.\nThree? Four."
    assert text_lines(text, None) == ["One. Two.", "Three? Four."]
    assert text_lines(text, 3) == ["One. ", "Two.", "Three? ", "Four."]


@pytest.mark.parametrize(
    ("text", "sentences"),
    [
        ("Dinner is ready. Come home!", ["Dinner is ready.", "Come home!"]),
        ("On mange à midi. Tu viens ? Oui !", ["On mange à midi.", "Tu viens ?", "Oui !"]),
        ("Yemek hazır. Geliyor musun?", ["Yemek hazır.", "Geliyor musun?"]),
        ("العشاء جاهز. متى تصل؟ نحن في البيت", ["العشاء جاهز.", "متى تصل؟", "نحن في البيت"]),
        ("کھانا تیار ہے۔ تم کب آؤ گے؟ جلدی آنا۔", ["کھانا تیار ہے۔", "تم کب آؤ گے؟", "جلدی آنا۔"]),
        # Often typed without a space. Neither mark is used inside a number or a web address.
        ("کھانا تیار ہے۔جلدی آنا", ["کھانا تیار ہے۔", "جلدی آنا"]),
        ("متى تصل؟نحن في البيت", ["متى تصل؟", "نحن في البيت"]),
        ("Really?! Yes... see you… bye", ["Really?!", "Yes...", "see you…", "bye"]),
        ('He said "come home." Then he left.', ['He said "come home."', "Then he left."]),
        ("ok. see you", ["ok.", "see you"]),
        ("Do you want it? No. I am full.", ["Do you want it?", "No.", "I am full."]),
    ],
)
def test_a_sentence_ends_at_its_mark(text, sentences):
    assert cut(text) == sentences


@pytest.mark.parametrize(
    "text",
    [
        "Votre solde est de 1.500 dirhams",
        "Total 1.500,75 or 2.30 today",
        "المبلغ 1.500 درهم",
        "Track it at https://example.com/a.b?id=5&x=1 today",
        "www.example.com has the list",
        "Dr. Lee will see you at 5 p.m. today",
        "Rendez-vous avec M. Petit",
        "الموعد مع د. سامي",
        "Jl. Melati No. 5 dekat sekolah",
        "Jumpa En. Ahmad dan Pn. Siti di sekolah",
        "Adres: Mah. Atatürk Cad. Lale Sok. Deniz",
        "Total Rp. 50.000 dan Rs. 500",
        "5. sınıf gezisi yarın",
        "no full stop at all and it goes on " * 20,
        "",
        ".",
        "...",
    ],
)
def test_numbers_addresses_and_abbreviations_are_not_cut(text):
    # Mutant: cut at every dot.
    assert cut(text) == [text.strip()]


def test_a_web_address_at_the_end_of_a_sentence_still_ends_it():
    assert cut("See www.example.com. Thank you.") == ["See www.example.com.", "Thank you."]


@pytest.mark.parametrize("unit", [".", ".x", ". ", "؟", '."', "a. "])
def test_a_text_full_of_marks_is_cut_in_time(unit):
    # Mutant: a pattern that starts again at every dot. 16,000 characters are the longest text the engine takes.
    text = (unit * 16_000)[:16_000]
    started = time.process_time()
    assert "".join(split_sentences(text)) == text
    assert time.process_time() - started < 2


def numbered(*lengths):
    whole = list(range(sum(lengths)))
    ends = [sum(lengths[: i + 1]) for i in range(len(lengths))]
    return whole, [whole[end - length:end] for end, length in zip(ends, lengths)]


@pytest.mark.parametrize(
    ("most", "expected"),
    [
        (None, [[0, 100]]),
        (99, [[0, 100], [40, 100], [0, 40]]),
        (3, [[0, 100], [70, 100], [40, 70], [10, 40], [0, 10]]),
        (1, [[0, 100], *([start, start + 10] for start in range(90, -1, -10))]),
    ],
)
def test_the_whole_is_read_first_and_then_the_sentences_from_the_newest(most, expected):
    # Mutants: count wrongly, never start the count again, or leave out the whole text.
    whole, sentences = numbered(*(10,) * 10)
    lines = [whole] if most is None else sentences
    parts = split_parts(whole, lines, ROOM, 64, most)
    assert [[part[0], part[-1] + 1] for part in parts] == expected


@pytest.mark.parametrize("most", [None, 1, 3, 99])
@pytest.mark.parametrize("lengths", [(5,), (300,), (5, 300, 5), (126, 1), (1,) * 130, (60, 0, 60, 60)])
def test_every_piece_is_in_a_part_whatever_the_number_of_sentences(most, lengths):
    whole, sentences = numbered(*lengths)
    parts = split_parts(whole, sentences, ROOM, 64, most)
    assert parts[0] == whole[:ROOM]
    assert {piece for part in parts for piece in part} == set(whole)
    assert all(0 < len(part) <= ROOM for part in parts)


def test_one_sentence_is_still_read_once():
    whole, sentences = numbered(20)
    assert split_parts(whole, sentences, ROOM, 64, 1) == [whole]


def test_the_number_belongs_to_one_language(monkeypatch):
    monkeypatch.setattr(own_model_service, "PART_SENTENCES", {"fr": 3})
    assert (part_sentences("fr"), part_sentences("ar"), part_sentences(None)) == (3, None, None)


def test_a_text_reaches_the_model_in_the_parts_of_its_language(monkeypatch):
    # Mutants: forget the number on the way to the cut, or use it for every language.
    monkeypatch.setattr(own_model_service, "PART_SENTENCES", {"fr": 1})
    text = "Un. Deux.\nTrois."

    def pieces(piece_text):
        return [ord(letter) for letter in piece_text if letter.isalpha()]

    def read(lang):
        return ["".join(map(chr, part)) for part in text_parts(text, lang, pieces, ROOM)]

    assert read("fr") == ["UnDeuxTrois", "Trois", "Deux", "Un"]
    assert read("ar") == read(None) == ["UnDeuxTrois"]
