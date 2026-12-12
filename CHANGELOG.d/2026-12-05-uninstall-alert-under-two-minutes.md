### Server — the uninstall alert no longer waits for the five-minute tick (#1487)
- A dedicated one-minute probe tick replaces the five-minute silence tick for the uninstall probe, and a phone that just reported losing device admin is probed after one minute of quiet instead of five.
