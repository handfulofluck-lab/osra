### Android child — an app's own sign-up pages no longer read as a chat (osra#2547)

- For every monitored app except WhatsApp, a page with a text field and no message list at all is
  treated as a form (phone number, code, email, name, password) and nothing from it is captured or
  queued — Telegram's "Your Phone", "Verification code" and "Add Email" pages no longer raise a
  "concerning message" alert for the parent.
- A chat keeps being read exactly as before: it has both the field and the list, also with one
  single message or a very short contact name; a page whose list cannot be read still counts as a
  chat, and a page without a text field (a channel) is unchanged. In doubt a page is read, never
  silently dropped: a walk cut short by the capture budget, an unread child, or metadata whose
  getter throws all leave "no list" unproven, and the page is read.
- Not solved here: settings and similar pages without a text field — nothing on them safely says
  "not a chat", so they stay as they are today.
