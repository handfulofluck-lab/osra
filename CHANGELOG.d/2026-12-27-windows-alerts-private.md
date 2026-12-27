### Windows — Windows alerts carry only what the parent needs (#231, #165; draft)
- A Windows app alert now carries only what the parent needs; the foreground window's text is neither collected, sent nor written to any log line.
- The local URL log keeps the domain only; whatever an address had beyond the domain is not stored and not uploaded.
- Rows: `WindowAlertPrivacy231Tests` (`AnAppAlertCarriesNoWindowTitle`, `ProcessMonitorCollectsNoWindowTitleAndLogsNone`, `TheUrlLogRowKeepsOnlyTheDomain`), each red on `main`. The whole-computer web filter and its proxy log lines are not in this tree (#2095/#2157), so the proxy rows of #231 and the #165 logger line are gone with it.
