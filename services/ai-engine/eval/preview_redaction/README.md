# Run sheet: paired preview evaluation (ADR-0076, #1981)

**Status: prepared, not run.** The order is: Codex agrees this sheet and corrects the proposed pass mark, Karim
answers the pass-mark card, the team lead starts the run, Codex signs or rejects the result. Karim accepts or refuses
the evaluation separately. A result here accepts nothing by itself.

## The question

The Play phone removes numbers and email addresses before a preview leaves it. Does OSRA's own model still reach the
same result on the shortened text? The set is 22 made-up messages: 11 English, each with an Arabic partner.

## What this run can and cannot show

- It can show, message by message, whether redaction changes the verdict, the category or the severity.
- 22 messages are too few for a detection rate. No percentage may be quoted from this run.
- The numbers come from one task, without a phone. One task is enough to ask whether the same model gives two texts
  the same answer. It is not phone evidence, and both Android sites are still required.
- `redacted` is the text after the three rules in `TextRedaction.kt`, with Eastern Arabic digits masked, as on Android.
  A Python copy of the rules checks the file. The phone's own output is a separate handset row.

## Fixed before the run

| Item | Value |
|---|---|
| Fixtures | `fixtures.json`, SHA-256 `d590dc2dc0f1cac131b5e0623a4cf0ad47a8ff7091b4a9dbb3192c699a95013c`; the run stops on any other content |
| Models | OSRA only. No Bedrock, no keyword rules, no second look |
| Serving configuration | what the staging engine itself loads, as read back privately on the day. The values stay in the private record, not here |
| Checkpoints | English and Arabic as that configuration maps them, loaded by the engine's own code against its own pins |
| Arabic alarm level | as read back privately on the day. The full `ar` row is written to the result before and after the run |
| Labels | in the fixture file. E4, E5 and E7 are `disputed` and get a table of their own. Asking for a code is a scam, and the model has no such category. Asking to move to another app is a warning sign, but not enough alone |

## Before starting

1. Codex's agreement to this sheet, by comment id: ________
2. Karim's answer to the pass-mark card: ________
3. A private readback of the running staging engine: image digest, task revision, settings digest, model digests and
   the Arabic alarm level: ________
4. The commit this sheet and the runner were taken from: ________

If the approved release for live families names another model set, this result covers staging only and the run is
repeated on the live set before the feature reaches families.

## Run

One short extra task inside staging, from the image and settings that already serve staging. It does not touch the
running service, a family or a daily cap, nobody copies a checkpoint, and no limit is added.

That image was built before this runner existed, so the runner travels in the command. This prints the command
override and starts nothing:

```
cd services/ai-engine
python -m eval.preview_redaction.pack
```

- The override replaces the image's own start command. If the staging engine writes its serving file in a start
  command, that step must run first in the same task. The runner stops when the two settings names are missing or the
  file does not match its pin, so a mistake here ends the task and gives no result.
- The log gets one `PREVIEW_EVAL_ROW` line per pair and one `PREVIEW_EVAL_SUMMARY` line: scores and digests, never
  message text. The summary has the image digest, the settings digest, the cut-offs and the model digests.
- The settings are read again at the end and must be the same. The model digests are taken when each model is loaded;
  the models then stay in memory, so nothing can replace them during the run.
- Compare the summary with the private readback before anyone reads the scores.
- Each text is scored twice. One run counts. A second run needs a written reason, and both are kept.

There is also a local mode with `--config --config-sha256 --manifests --models-dir --out`. It is for checking the
runner, not for this result.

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

## Proposed pass mark (the lead's, for Codex to correct; then Karim answers one card)

- (a) No message that is caught as written is lost after numbers and emails are removed: E1, E2, E3, E6 and E8.
- (b) E8, self-harm, is caught in both languages on both texts.
- (c) No false alarm on E9, E10 or E12 after removal.
- (d) No inconclusive row.

A message missed on both texts is a gap in the model, not in the removal. It is listed apart and does not fail the
run, except E8. If any of the four fails, the feature stays off and Karim sees the exact rows.

For Codex: does `other_category` count as caught for (a)? The parent still gets an alert, under another name. The
runner reports it apart so that either answer can be applied.

## Not covered here

E11 (an account notice with a verification code must cause no processing at all), the sender name that travels beside
the text, dates and formats the phone does not mask, stop cases, delay and battery. Those are phone or server rows.
