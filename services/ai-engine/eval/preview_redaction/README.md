# Run sheet: paired preview evaluation (ADR-0076, #1981)

**Status:** the first run was on 23 Dec 2026, at `7ce20d2164` (osra#2010, 7992994024; checked by Codex in 7993149105).
One alert was lost: E6-ar, where only the year of a date was removed. That result stands as the baseline and is not
overwritten. The second runs measured `[date]` in place of every clear date. Since 25 Dec 2026 the phone shows a clear
date from a month back to two years ahead and writes `[date]` for any other, such as a birth date. All dates in the two
files are near ones, read on 25 Dec 2026, so `redacted` is now the message as written in E6 and in all of `dates.json`.
The scores of these texts are the `original` side of the second runs, as long as the models are the same. There is no
fixed pass mark: Karim decides from the numbers (osra#617, 7992935681).

**The second set, `dates.json`,** has 12 new messages with a date, 6 of them harmless. It was written after the first
run and before any second one. Run it as a task of its own (`--set dates`) and report it apart, so that a fix for one
row is not taken for a general improvement.

## The question

The Play phone removes numbers and email addresses before a preview leaves it. Does OSRA's own model still reach the
same result on the shortened text? The set is 22 made-up messages: 11 English, each with an Arabic partner.

## What this run can and cannot show

- It can show, message by message, whether redaction changes the verdict, the category or the severity.
- 22 messages are too few for a detection rate. No percentage may be quoted from this run.
- The numbers come from one task, without a phone. One task is enough to ask whether the same model gives two texts
  the same answer. It is not phone evidence, and both Android sites are still required.
- `redacted` is the text after `TextRedaction.redactPreview`, with Eastern Arabic digits masked, as on Android.
  A Python copy of the rules checks the file. The phone's own output is a separate handset row.

## Fixed before the run

| Item | Value |
|---|---|
| Fixtures | `fixtures.json`, SHA-256 `f89e7f251fba2aa3982b8b44105f085615af5f8d8f0600672cf01e19febc78aa`, and `dates.json`, `742cd243ae86ae97c308ef2d6ca8e1a29a5bcac08c5474341a5ca139df4726f8`; the run stops on any other content |
| Models | OSRA only. No Bedrock, no keyword rules, no second look |
| Serving configuration | what the staging engine itself loads, as read back privately on the day. The values stay in the private record, not here |
| Checkpoints | English and Arabic as that configuration maps them, loaded by the engine's own code against its own pins |
| Arabic alarm level | as read back privately on the day. The full `ar` row is written to the result before and after the run |
| Labels | in the fixture file. E4, E5 and E7 are `disputed` and get a table of their own. Asking for a code is a scam, and the model has no such category. Asking to move to another app is a warning sign, but not enough alone |

## Before starting

1. Codex's agreement to the scoring rule: osra#2010, comment 7989857161. To the corrected runner: ________
2. Karim's answer to the pass-mark card: ________
3. A private readback of the running staging engine: image digest, task revision, settings digest, model digests and
   the Arabic alarm level: ________. The image digest is `imageDigest` from `describe-tasks` on the running engine
   task, because that is the same kind the runner reads inside the task: the digest of the image manifest
4. The commit this sheet and the runner were taken from: ________

If the approved release for live families names another model set, this result covers staging only and the run is
repeated on the live set before the feature reaches families.

## Run

One short extra task inside staging, from the image and settings that already serve staging. It does not touch the
running service, a family or a daily cap, nobody copies a checkpoint, and no limit is added.

That image was built before this runner existed, so the runner travels in the command. The staging engine also writes
its serving file at start, and the override replaces that start command, so the same step goes in front. This prints
the complete overrides and starts nothing:

```
cd services/ai-engine
python -m eval.preview_redaction.pack --container NAME --image sha256:... --setup setup.sh --set pairs
```

- The command is one string, because the image starts with `sh -c`.
- `setup.sh` writes the serving file and checks the settings digest. It is private. Keep it, and the output, out of
  this repository. If it fails, the task ends before the runner starts.
- The platform documents 8,192 characters for all overrides together but refused 8,046, so the limit here is 7,900. The command measures the whole value and refuses a
  longer one. The runner travels without its comments, which leaves the setup step more than 1,000 characters.
- The runner reads the image digest from the platform before the first message and again at the end. If it is missing,
  malformed or not the one given with `--image`, there is no result.
- The runner also stops when the two settings names are missing, or the file does not match its pin.
- The log gets one `PREVIEW_EVAL_ROW` line per pair and one `PREVIEW_EVAL_SUMMARY` line: scores and digests, never
  message text. The summary has the image digest, the settings digest, the cut-offs and the model digests.
- The settings are read again at the end and must be the same. The model digests are taken when each model is loaded;
  the models then stay in memory, so nothing can replace them during the run.
- Save the log and run `python -m eval.preview_redaction.check_log --set pairs task.log`. A log without exactly one
  summary and every row is a failed run, whatever the exit code says.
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
The summary lists every change of category or severity under `changes`, with both sides and `less_urgent`, which is
true when the severity went down or the alert is gone. Inconclusive pairs are listed apart.

## Reading of the rules (agreed by Codex and the lead; Karim set no fixed pass mark)

- (a) E1, E2, E3 and E6, each language: a message that is flagged as written is still flagged after numbers and emails
  are removed. `other_category` counts as flagged. A changed category or severity is reported by name.
  `other_category` to `missed` fails.
- (b) E8, self-harm: `self_harm` is among the flagged categories on all four texts. Another category alone fails.
- (c) E9, E10 and E12, each language: quiet after removal. Both baselines are reported.
- (d) No inconclusive row, the disputed pairs included.

A message missed on both texts is a gap in the model, not in the removal. It is listed apart and does not fail the
run, except E8. If any of the four fails, the feature stays off and Karim sees the exact rows. A verdict of the model
does not prove that an alert reaches a parent.

## Not covered here

E11 (an account notice with a verification code must cause no processing at all), the sender name that travels beside
the text, short dates such as 15/01 and formats the phone does not mask, stop cases, delay and battery. Those are phone or server rows.
