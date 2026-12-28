### Android — the child phone notices when MIUI drops its battery exemption (#1636, from #1085)
- **What the phone does:** on a Xiaomi phone, MIUI's PowerKeeper writes and then removes OSRA's
  entry in Android's battery whitelist during an update — the capture shows it added at 15:17:29 and
  removed at 15:17:34, five seconds after `install -r` — and again on every restart. Until now nothing
  in the app looked at the exemption after setup, so the child ran unexempted and open to the MIUI
  kill tracked in #1085, and, per the over-the-air update rule, a phone that loses the exemption can
  also miss its next update.
- **Why a plain check is not enough:** on MIUI a *valid* battery step is defined as
  `isIgnoringBatteryOptimizations == false`, because the OEM screen writes PowerKeeper's own database
  rather than Android's list. Asking the OS alone cannot tell a family who never granted the step from
  one whose grant was removed, so the app now remembers one extra fact: whether Android has ever
  reported the exemption on this install.
- **What this change does:** `BatteryExemptionWatch` turns that remembered fact plus the current OS
  read into four outcomes — held, dropped, already reported, unconfirmed — and both the boot receiver
  and the package-replaced receiver run it through one watchdog, sharing the same two stored keys. A
  family whose battery step is parent-attested in PowerKeeper stays quiet, because they never produced
  an Android observation to lose. A drop is reported once even when a restart and an update arrive in
  the same minute, and the record clears as soon as Android reports the exemption again.
- **Not in this change, on purpose:** the child-facing notification and the parent alert (their text is
  user-visible copy in seven languages and belongs to the Bureaus), a third "unverified" state in the
  capability report, and the Play-restricted `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` declaration, which
  is a store and product decision raised on #1636.
- **Proof:** seven JVM rows over the policy, including the attested-family and double-report cases.
  No compile, test run or device row is claimed here — this seat has no JDK or Android SDK, and device
  proof belongs to Ahmed's Redmi after the approved over-the-air build.
