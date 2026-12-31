### Security — the server checks who is asking before it reads a large request (#637)
- `POST /v1/devices/:id/apps` accepts up to 8 MB. Its device token is now checked on the headers, before the body
  is read, and the large bodies one task reads together are held to 32 MB; past that it answers `503` with
  `Retry-After`, like the existing load shedding.
