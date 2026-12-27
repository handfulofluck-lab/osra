# ADR-0088 — The ten-minute summary skips the lines a parent had on the screen

- **Status:** proposed.
- **Date:** 2026-12-25
- **Deciders:** Karim (18 December 2026, #617: skip only the flagged lines the receiving parent actually saw in the
  alert's details, per parent; when in doubt, notify). Claude drafted the design from the cases on #1139.
- **Related:** #1139, #1029, ADR-0011 (parent notifications), ADR-0013 (retention and erasure), ADR-0014 (family roles).

## Context

After the first pushes, new flagged lines from the same app wait for one summary push after ten minutes. A parent who
is reading the alert when a line comes in is then told about something they have just read. The server knew only which
version the family had *reviewed*, for all parents together. It could not tell what one parent had seen.

## Decision

1. **The Parent app reports lines, not visits.** A line counts when every part of the flagged text itself has stood in
   the visible part of the alert's details at two checks in a row, half a second apart, with that page on top and the
   app in front. The messages shown around it are not measured. A text longer than the screen can be seen in parts;
   the parts must overlap by a row, so a skipped middle keeps the notification. What the system bars or the keyboard
   cover is not visible, and a new layout of the text starts again. Opening the alert, the feed, a refresh in the background or a failed load report nothing.
2. **The mark belongs to one parent.** `SocialLineSeen` holds the parent, the message id and the time. No route returns
   it, no live event carries it, and no other parent is told. It goes after two days (the nightly run), with the
   message, or with the parent.
3. **It is not a review.** The alert stays unreviewed for everybody until someone presses "Mark as reviewed".
4. **One decision for one push.** The summary covers all due alerts of one child and app. A parent is skipped only when
   every line that no push has announced yet, over all of them, is marked as seen by that parent.
5. **In doubt, notify.** Nobody is skipped when an alert in the group is urgent, when its lines can't all be named (more
   than 25 lines, or one without an id), or when a read fails. A stronger message still pushes at once, as before.
6. **A skipped summary stays skipped.** The app announces every delivery it finds in the alert list and has not shown.
   `AlertSummarySkip` is written together with the delivery, and `GET /v1/alerts` leaves that delivery out for that
   parent. This also holds for Parent apps from before this change. The note holds only the parent, the alert
   and the delivery, no message and no time. It goes with the alert, after up to a year, or with the parent. It can't
   go after two days like the marks: the app would then announce the old summary.
7. **Off by default.** Only `SUMMARY_SKIPS_SEEN_LINES_ENABLED=true` on the server turns this on. While it is off,
   neither record is written and every summary goes to everybody. It is off on every server, staging included, until
   the legal texts that name both records (version 4) are signed and online; the production check refuses the switch
   until then. The app still sends the ids, and the server drops them. Summaries skipped earlier stay skipped after
   turning it off.
8. **When everybody saw everything** there is no push, and no new ten-minute window either: the next line is announced
   at once instead of waiting for a summary.

## Alternatives

- *The seen count in "Mark as reviewed" (#1906).* It is one number for the family. Two alerts with one open line each
  look the same to it, and a review would silence the other parent.
- *The app hides the notification itself.* On iPhone the system shows it before the app runs, and a second phone of the
  same parent would still ring.
- *Report the count when the alert is opened.* This is what the decision rules out: opened is not seen.

## Consequences

- Two new kinds of personal data about the parent, which the privacy texts have to cover: that a parent had a certain
  message on the screen (two days, up to three with the nightly run), and that a parent's summary for an alert was
  skipped (as long as the alert, up to a year).
- One more small request while an alert is being read, and one more read when the alert list holds summaries.
- A line on the screen of a phone nobody is looking at counts as seen. The alert stays unreviewed and in the list.
- When one of two alerts was seen, the summary may still open the newer one, although the open line is in the other.
- Builds with the old details page report nothing, so their parents get every summary, as today.
