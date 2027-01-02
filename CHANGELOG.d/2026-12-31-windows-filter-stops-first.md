### OSRA Kids for Windows — the web filter ends first when the service stops (#624)
- The service stops its parts one after the other and has a limit for it. The web filter came last, so a slower part could use up
  the time before this computer's own DNS settings were back. It now comes first.
