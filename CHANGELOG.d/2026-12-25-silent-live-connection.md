### Parent app — a live connection that dies without a word is noticed (#1867)

- The app asks the live connection for a sign of life every 30 seconds. Without an answer it connects again and reads the positions once. Before, it kept waiting on a dead connection, for example after the phone slept, and showed the old position until someone pulled the page down.
