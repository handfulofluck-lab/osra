### OSRA Kids (Android): an SOS arrives sooner when the app was closed right after it (#2337)
- An SOS that is still waiting gets a second wake-up of its own, so it no longer depends on one timed job alone. It uses the same key as the first one, so the parent gets one alert.
- Nothing is sent once the SOS has ended or the phone was removed from the family. No new permission.
- Only the first try has the second wake-up. Later tries, after a missing network, wait as before.
