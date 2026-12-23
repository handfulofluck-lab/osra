### Parent app — switches for incoming message previews, hidden for now (#1981, ADR-0076)
- Social monitoring gets a family switch, "Check incoming message previews", and one switch under each supported app. They are for children whose phone has the Google Play edition of OSRA Kids. Everything starts off.
- Only the family owner can change the family switch. Other adults see it and a line that says so.
- If another adult changed a setting first, the app shows the current choice and asks for a new tap. It never repeats a switch-on by itself.
- The screen says when a phone lacks notification access, needs a newer OSRA Kids, or has not confirmed its status.
- Hidden in every build until the OSRA Kids side is ready (`OSRA_INCOMING_PREVIEWS`, off by default).
