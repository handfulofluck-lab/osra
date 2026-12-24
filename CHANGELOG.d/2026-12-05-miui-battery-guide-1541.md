### Child app — MIUI battery setup guide scrolls to OSRA and uses a one-tap Done confirm (#1541)
- The animated MIUI battery guide (`permission_guide/guide.html`) now scrolls down a realistic Autostart app list before toggling OSRA on, matching what parents see on Redmi/Xiaomi devices.
- Keeps the Autostart-first order (#1423), clearly separates Part 2 of 2 ("Battery: No restrictions"), and words the promoted one-tap confirm button as "Done, both are on" ("تم، كلاهما مفعّل") after returning from Battery saver so parents do not face a repeat prompt.
- UI/UX Bureau fixes (#1556): each guide caption now changes with the screen it describes (a screen op can carry its own caption), and the animation holds on "No restrictions" selected before returning to OSRA.
