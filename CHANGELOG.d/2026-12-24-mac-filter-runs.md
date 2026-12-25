### Mac web filter: everything it needs to start (#988)
- The host app now turns the filter on (`NEFilterManager`), not only installs the extension, and has `status` and `deactivate`.
- The extension bundle is complete: the provider is linked into its executable, `NEMachServiceName` and its app group are set, the bundle carries its identifier's name, and generating the Xcode project no longer rewrites the checked-in plists. The signing script embeds one profile in each bundle and signs the extension first. CI checks the bundle's shape on every Mac build.
- A connection for which macOS gives no site name is named from its own first bytes (TLS server name or HTTP `Host`).
- Helplines are never blocked on the Mac (#1811): the daemon now fetches them and publishes them with the policy.
- The extension states which policy version it holds, and the daemon reports from that. `web_filter` is at best `degraded` until the signed browser row passes. The once-a-minute refresh now runs (it relied on a run loop the extension does not have).
- Not in this change: internet pause (#990), SafeSearch, blocked categories, and any run on a signed Mac.
