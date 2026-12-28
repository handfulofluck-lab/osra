### Android child — 3+3 message context now reaches the parent (#1479)
- The child app's request signer signed `POST /v1/social/scan` but not `POST /v1/social/context`. The server checks both with the same device HMAC (`authenticateInternalRequest`), so every context upload was refused with `401 missing_signature` and no alert ever stored its context.
- Measured in the 9 Dec staging test (Child Full 1688, API `osra-staging-api:42`): 24 context uploads, all 401. No `SocialEvent` had a `contextCipher`, including the two alerts whose WhatsApp contact was certain.
- Fix: `SignatureInterceptor` now signs `v1/social/context` (new route code `social_context`). The unit test covers the signed headers and the route classification.
