### Hosting: the firewall's log keeps no pairing code of an allowed request (#637)
- A pairing code is part of the web address, and the live server's firewall kept that address for 90 days. Allowed pairing requests are now left out of that log. Refused ones stay, so guessing can still be seen.
- Nothing changes on any server until the next approved update of the live server's settings.
