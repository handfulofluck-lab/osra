### Child iPhone — SOS with location (#2030)
- OSRA Kids has an SOS button at the top of its home screen: 5 seconds to cancel, then an alert to the parents with the
  phone's position when it has one. A missing position or permission never delays the alert.
- Offline, the SOS is saved on the phone and sent when the connection returns, for up to 24 hours, also while the app is
  suspended. After a force-quit it is sent when the app is opened again.
- "Alert sent" appears only after the server confirmed that it stored the alert. A refusal is shown at once.
- It works while a parent has locked or paused the phone, because OSRA Kids stays openable. All 7 languages, with the
  Android app's wording.
- Checked by tests on the CI simulator only. The run on a real iPhone is still to be done.
