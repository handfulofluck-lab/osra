### API — an alert names the messages that may be older than their reading

- `maybeOlderEventIds` in an alert's metadata names the lines of an open chat that have no time of their own and may have
  been written long before the phone read them. The Parent app can then say so on the alert's page. A line that has just
  arrived in an open WhatsApp chat isn't named. No phone sends the needed times yet (ADR-0096, #1430, #2351).
