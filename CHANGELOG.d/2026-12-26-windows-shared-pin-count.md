### Windows — the PIN pages share one count (#1133; draft)
- After too many wrong tries, the page that asks for the parent PIN says how long to wait, as on Android. A parent can always unlock the computer from their phone.
- Pairing on a bad connection: each request to the server has 15 seconds, so the window says within that time that it failed. While the parent decides, a slow answer no longer ends the pairing.
- The Parent app shows a Lock, Pause, Unlock or Resume as confirmed when the computer has confirmed it. A row checks that the page is in front.
- The window that connects the computer always gets an answer, also when something fails that nobody expected.
- The lock page comes back to the front by itself.
- After a wrong PIN the lock page says so in words.
- A Lock that comes right after the computer was connected is shown. When a Pause becomes a Lock, or the daily limit becomes bedtime, the page changes its words, and a PIN that somebody is typing stays.
- After connecting a computer, the parent chooses the child’s Windows account in the same window, within 30 minutes.
- The lock page has an Accessibility button that starts Windows’ Narrator, Magnifier or On-Screen Keyboard for it, for every kind of Windows account. Where Windows doesn't allow that, the page has large number keys and can read itself aloud. The number keys look switched off whenever the PIN field takes no digits. A right PIN that was typed too soon, so that its first digits are missing, is asked for again and never counts as a wrong try. It never says a digit of the PIN. The SOS keys also work after the unlock when OSRA started during the lock. After the right PIN the computer stays open until the next Lock, Pause or end of the screen time.
