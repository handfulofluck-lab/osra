### Child Android — staged WhatsApp producer lifecycle (#1305 item 6, draft)

- Adds a staging-only, consent- and pairing-gated in-memory producer for the item 7 chat-context handoff. Scopes are bounded and invalidated on consent withdrawal, app opt-out, service pause and re-pair; the producer and existing scan queue receive the same occurrence ID. The production scan payload and scoring path are unchanged.
- Verification so far: the Android-free Kotlin/JUnit cycle measured RED 20/7 and GREEN 21/21. The standard Android Gradle suites are still required. Real WhatsApp direction and verified-chat-key selectors have not been measured, so `Capture` leaves both null and no staged line is emitted yet. This draft is not item 6 acceptance or handset evidence.
