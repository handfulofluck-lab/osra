### Parent app — "How to talk about this" appears only on real concerns (#1297)
- The coaching card now shows only when the alert's category has a dedicated card: self-harm, grooming,
  cyberbullying, sexual content, violence, hate speech, social concerns, gaming chat and screen-time alerts.
  A blocked site or app, an app request, tamper, data cleared, SOS, ring and any unknown category show no card,
  and the generic "A calm first conversation" card no longer appears on an alert (UI/UX Bureau decision on #1297).
- No new strings. Tests: `coach_test.dart` (three `coachCardForAlert` rows and two dialog rows) and
  `coach_card_alert_frames_1297_test.dart` (16 full-screen rows, EN/AR, light/dark, 390 and 320 at 200%).
