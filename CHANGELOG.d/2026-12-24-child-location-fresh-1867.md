### OSRA Kids for Android: the child's position stays fresh (#1867)
- When no new position comes in for 6 minutes, the phone asks for one that is at most a minute old. Before, Android
  could repeat an old position and nothing asked for a new one. Without reception the phone asks less and less often,
  down to every 30 minutes.
- A position the phone has already sent isn't sent again as if it were new.
- Walking counts as moving: a position every 30 seconds instead of every 5 minutes. Before, only more than 18 km/h did.
  **Cost:** on a walk the phone finds its position ten times as often and sends it once a minute, until three minutes
  after the walk ends.
- A phone that lies still sends its positions every 10 minutes instead of about every 15.
- After a long time without internet, the phone sends its saved positions in parts, the newest first. The server refuses
  more than 500 at once, so before, every upload could fail from then on.
- The phone's log says when each position was taken, how exact it is and whether it was sent. It never says where.
- Tested with unit tests only. The walk with a real phone and the battery use are still to be measured.
