### Child Android — live open-chat capture re-read (#1305 item 6)

- Uses the active window root rather than assuming an accessibility event's source contains the whole conversation. A bounded trailing re-read captures the settled message list after a header/list burst, with one job per WhatsApp package and cancellation on consent, opt-out, pause and re-pair. Existing certain-visit keys, uncertain scanning and staging-only context behavior are unchanged.
- Fail-before: `SocialCaptureTest` ran 14 tests with exactly the new row-only and header-then-list cases failing (`List is empty` and the 4-second trailing timeout). Green, complete Full + Play and current-device evidence are recorded on the fix PR before readiness. No production-enablement or release claim is made here.
