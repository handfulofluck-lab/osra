### CI — the iPhone job starts one simulator and compiles the test app once

- iOS CI's `test-ios` starts its simulator once and keeps it for all four test steps. The Keychain, launch and escape steps share one Debug build folder. No test, scheme, configuration or target changed, and the Release build and its checks stay separate (osra#2100).
