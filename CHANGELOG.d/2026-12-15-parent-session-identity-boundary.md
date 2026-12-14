### Parent app — family session state ends when the signed-in identity changes
- Replaces the root provider container and router at account, family and server boundaries, with generation-fenced token refresh and WebSocket setup so old asynchronous work cannot populate the new session.
- Preserves same-account bootstrap and token rotation; synthetic controls cover delayed responses, retained navigation and refresh races. Push and persisted-cache fences remain part of the same verification scope before release.
