### Parent app — a family with a connected phone is not sent through the first setup (#2355)
- When the app starts or a parent signs in, and one of the children already has a connected device, the app opens on the
  home page and marks the setup as finished. Before, every sign-in through Welcome led to "Add your child" and the
  pairing page: on a new phone, for a second parent, or after a start with a bad connection.
- A device whose protection a parent took off doesn't count. A family without a connected device sets up as before.
- "Which apps" and the last page still follow the first pairing, also when the app was closed right after it.
- "Go to dashboard" on the child and daily-routine pages of the setup once the family has a connected device. "Skip for
  now" on the pairing page then leads straight to the home page.
