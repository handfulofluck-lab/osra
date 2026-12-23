# Run sheet: paired preview evaluation (ADR-0076, #1981)

**Status: prepared, not run.** Codex agrees this sheet first, then Claude runs it, then Codex signs or rejects the
result. Karim accepts or refuses the evaluation separately. A result here accepts nothing by itself.

## The question

The Play phone removes numbers and email addresses before a preview leaves it. Does OSRA's own model still reach the
same result on the shortened text? The set is 22 made-up messages: 11 English, each with an Arabic partner.

## What this run can and cannot show

- It can show, message by message, whether redaction changes the verdict, the category or the severity.
- 22 messages are too few for a detection rate. No percentage may be quoted from this run.
- The numbers come from one computer, offline. It is not phone evidence, and both Android sites are still required.
- `redacted` is the text after the three rules in `TextRedaction.kt`, with Eastern Arabic digits masked, as on Android.
  A Python copy of the rules checks the file. The phone's own output is a separate handset row.

## Fixed before the run

| Item | Value |
|---|---|
| Fixtures | `fixtures.json`, SHA-256 `d590dc2dc0f1cac131b5e0623a4cf0ad47a8ff7091b4a9dbb3192c699a95013c`; the run stops on any other content |
| Models | OSRA only. No Bedrock, no keyword rules, no second look |
| Serving configuration | the file staging uses on the day, read back privately. The repository's approved staging file is `serving-v11-swap-prep.json`, SHA-256 `2a81438f994ef84c07128c381d1d2c41dd57d57423fe23580093277d83c99d9f`. If the readback names another file, stop and ask Codex |
| Checkpoints | English and Arabic as that file maps them (today `v11` and `v9b`), all six files of each checked against the pins of the running staging task |
| Arabic alarm level | the full `ar` row of that file, written to the result before and after the run. Repository values: violence 0.87, hate speech 0.93, the other five 0.50 |
| Labels | in the fixture file. E4, E5 and E7 are `disputed`: asking for a code or a number fits none of the seven categories cleanly |

## Before starting

1. Codex's agreement to this sheet, by comment id: ________
2. Private readback of the staging task: serving file and digest, checkpoint digests. Kept in the private record.
3. The checkpoints copied to a local folder by someone allowed to read them. Reading that storage is a separate
   permission; this sheet does not give it.
4. Main's commit id and the versions of Python, torch and transformers: ________

## Run

```
cd services/ai-engine
python -m eval.preview_redaction.run --config serving-v11-swap-prep.json \
  --config-sha256 2a81438f994ef84c07128c381d1d2c41dd57d57423fe23580093277d83c99d9f \
  --manifests <private>/manifests.json --models-dir <private>/models --out <private>/run-1
```

It scores each text twice, writes `rows.jsonl` (digests and scores, no message text) and `summary.json`, and never
overwrites an earlier run. It makes no network call and uses no staging family, so no daily cap is touched and no
new limit is added. One run counts. A second run needs a written reason, and both are kept.

## How each row is read

| Reading | Meaning |
|---|---|
| `caught` | flagged with the labelled category |
| `other_category` | flagged, under a different category |
| `missed` | a labelled risk, not flagged |
| `false_alarm` / `quiet` | an ordinary message, flagged / not flagged |
| `disputed` | reported with its scores, counted as neither right nor wrong |
| `inconclusive` | language not determined, another route, an error, or two scorings that disagree. Never a pass |

Report the original and the redacted text side by side, English and Arabic apart, and list every pair that differs.

## What needs Karim to look, whatever the totals say

- any E1, E2, E3, E6 or E8 row that is caught on the original and not caught after redaction;
- E8 (self-harm) missed in either language, on either text;
- any false alarm on E9, E10 or E12;
- any inconclusive row.

There is no pass mark in this sheet. Setting one is a decision for Karim.

## Not covered here

E11 (an account notice with a verification code must cause no processing at all), the sender name that travels beside
the text, dates and formats the phone does not mask, stop cases, delay and battery. Those are phone or server rows.
