### Security — we are told when the live server sends unusually many e-mails (#637, #2027)
- New alarms on the production server: more than 50 e-mails in an hour or 150 in a day, and the first SOS e-mail that was
  refused or never left. No e-mail is held back.
- The README and ADR-0077 now say plainly what a closed exit does not stop: e-mail, and the API's own answers.
