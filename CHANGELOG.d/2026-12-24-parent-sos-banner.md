### Parent app: the time of an SOS fits into the small notification (#2027)
- The notification of an SOS now starts with "At 14:05." or "At 14:05. Arrived late." instead of repeating "SOS pressed" from its title. A closed notification shows one line, and the time was cut off there. The opened alert keeps the full sentence.
- When only the arrival of an SOS is known, for example because the child's phone was restarted while it waited, the app says "Received at 22:00." and "SOS received at 22:00.", and no longer "SOS pressed at 22:00."
- When neither the location nor the press has a time, the alert names no age for the location: "The time of this position is not known."
