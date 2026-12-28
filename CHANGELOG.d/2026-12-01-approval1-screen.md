### Parent app — Approval 1 screen from the server's approved pack (#1371)
- When `GET /v1/consent-copy` serves a top-level `approval1` block, the sign-up consent step renders it
  verbatim: title, notice, checkbox label and accept label from the server, document links whose labels
  the notice itself provides, and the billing addendum when present.
- The accept action stays inactive until the box is ticked, and register sends that pack's
  `textVersion` with the locale. A copy without `approval1` keeps the legacy consent row unchanged.
- The app adds no legal copy and no Arabic; a document the notice does not name gets no button rather
  than an invented label. The server keeps Approval 1 off until the approved copy and Arabic exist.
- Tests: 4 synthetic-fixture rows (render and gating, link labels plus addendum, legacy fallback,
  `textVersion` on the wire); the legacy register suite stays 18/18.
