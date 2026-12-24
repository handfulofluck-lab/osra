# 2026-11-29 — Parent client build header (#1305 item 16)

- Parent app requests now send `X-OSRA-Client` as `parent-app/<version>+<build> (<platform>)`, using the existing server parser's contract. The identity is read once per Dio client and cached.
- The same interceptor covers ordinary `ApiClient` calls, token refreshes and retries, and the separate background-alert wake client. A failed native package-info lookup preserves legacy no-header behavior and is retried on the next request.
- `test/client_identity_test.dart` checks the exact Android and iOS wire values, the background wake, and per-client caching. Removing the cache makes the caching row fail with two reads instead of one.
