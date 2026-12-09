### Android Child Full — check for signed updates (#1425)

- Child Full checks for a signed update on startup after boot or pairing and every 12 hours. Android can ask the child to confirm installation. The Phone setup screen reports missing install permission and an expired update feed.
- The Full release build checks that the updater channel matches the configured API origin before compiling its trust settings.
- The staging signer, rolling release assets and first update on a handset are verified separately during the combined-build preflight.
