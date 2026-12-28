### API — internet request receipt maps expiry consistently and reports read-time superseding (#969)
- `GET /v1/controls/children/:childId/status` and `GET /v1/devices/:id/commands/history` now share one
  read-time mapping (`effectiveCommandStatus`): at or after `expiresAt`, `pending` reads `expired` and
  `delivered` reads `unconfirmed`; every other status is returned as stored. Stored rows are never rewritten.
- The child-wide internet receipt adds an optional per-device `supersededBy: { commandId, type, status }`
  when that device has a strictly later `pause_internet` or `resume_internet` command (any origin, either
  direction). Equal timestamps never supersede; original targets, IDs and statuses stay intact; `unknown`
  and removed/unpaired devices are never marked superseded. One extra read is limited to the child's
  still-paired target devices; no writes or schema changes.
- Tests: `services/api/test/child-internet-status-969.test.ts` covers the seven A4 receipt cases, the
  older-command negative control, equal-timestamp tie, newer same-direction command, removed/replaced
  device, exact expiry boundary and a clock sampled after the last awaited read, plus history parity.
- Local evidence (reported separately): focused suites passed (new file 15/15; five related suites
  136/136). A local full-suite attempt ended in a process exit 139 (segfault), not a test assertion;
  the hosted CI API run on the PR is the full-suite evidence.
