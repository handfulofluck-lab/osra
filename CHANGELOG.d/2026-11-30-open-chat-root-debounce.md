### Child Android — retry chat capture after an unreadable window root (#1350)

- A missing or package-mismatched accessibility root no longer consumes the capture debounce slot. The next real row can be admitted immediately, while a debounce-rejected root is recycled without text traversal. This covers WhatsApp/WhatsApp Business's structured capture and the shared generic screen path used by the other currently mapped app families.
- Fail-first evidence: `SocialCaptureTest` completed 18 tests with exactly the two new root/debounce cases failing, covering all 17 current package variants and a later reopen. The fixed run passed 18/18. Full Full/Play gates, independent review and an approved device rerun remain required; no device acceptance or production-enablement claim is made here.
