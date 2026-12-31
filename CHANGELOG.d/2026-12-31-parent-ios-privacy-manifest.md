### Parent app on iPhone: Apple's privacy manifest
- The app now carries `PrivacyInfo.xcprivacy`, which says what our own code sends off the phone. Nothing in the app
  behaves differently.
- The iPhone build fails if the file is missing from the built app, and lists every package's own file.
- The rows, their reasons and the packages: `docs/store/apple/privacy-manifest-parent.md`.
