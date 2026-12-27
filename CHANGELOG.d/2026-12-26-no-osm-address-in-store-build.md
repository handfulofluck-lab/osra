### Fixed
- **A store build of the Parent app no longer holds the address of OpenStreetMap's server** (issue #632). The app never
  used it there, but the text stood in the file, because the switch for test builds was read while the app runs. It is
  now left out when the app is built. Test builds with `OSRA_TEST_OSM_MAPS` are unchanged.
