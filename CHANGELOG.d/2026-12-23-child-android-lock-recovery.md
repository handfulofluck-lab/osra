### Child app (Android) — background recovery uses the same exceptions for Lock as the service
- Work ticks, service revival, app start and boot now go through one check before Lock is raised. It stays away from
  SOS, the PIN screen, a ring, a call and the emergency dialer, and does nothing when Lock is already on screen.
- A lock that was held back is looked at again within 30 seconds.
