### Android Parent staging builds

- Reject staging APKs with missing Maps configuration. Parent 1855 contained a blank Maps manifest entry and rendered a blank map during the SOS test (#1206). The build checks the packaged entry without logging the value. Tiles and pin rendering still need a signed-device check.
