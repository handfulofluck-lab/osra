### Parent app: no "Install anyway" help in a store build (#1646)
- The help for OSRA Kids Full ("tap Install anyway") now appears only in builds with `--dart-define=OSRA_FULL_CHILD_HELP=true`. It is off by default; the staging APK and the debug test APK set it.
- A store build with the switch on stops, on Android and on iPhone.
