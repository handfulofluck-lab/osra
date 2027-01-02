### OSRA Kids for Android — no wrong "A permission is missing" after a restart (#2647)
- Android connects the accessibility service a moment after it starts OSRA. A report sent in that moment told the parent
  that the permission was missing although it was on.
- When the switch is on, OSRA now waits up to two minutes for the service before it reports. A switch that is off is
  reported at once. If the service still isn't there after that, the parent hears it.
