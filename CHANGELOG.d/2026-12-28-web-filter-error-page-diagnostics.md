### Changed
- Windows web filter test: when a browser's error page shows no DNS code after polling, `Get-Page` now records `readyState`, `.error-code` and `body` presence, and `innerText`/`textContent`/`outerHTML` lengths from the first and last poll, with no page source in the log. The DNS-reason check and its empty-page negative self-test are unchanged.
