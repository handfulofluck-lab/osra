### AI engine — production serves OSRA's own models or says it cannot (#1963)
- With `OSRA_DEPLOYMENT_SCOPE=production` the engine loads only the models named in one release record pinned
  by SHA-256, and mounts no staging route, keyword answer or other provider (ADR-0077).
- New `/health/ready` stays at 503 until every served language passes controls that keyword rules cannot pass.
  It fails again if a model is lost or three recovery controls in a row fail.
- A failed call answers 503 with a reason code and no message text. No release record is committed yet.
- The engine serves only with a separate, pinned approval file that names the release record and four different reviews (`OSRA_AI_APPROVAL_SHA256`).
