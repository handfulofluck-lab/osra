### Mac: updates that install themselves, and no parent PIN (ADR-0041, proposed)
- The Mac's daemon installs its own signed updates instead of using Sparkle, which would ask for an administrator's password each time. Design only.
- The first Mac version has no parent PIN: the administrator's password already protects OSRA there.
