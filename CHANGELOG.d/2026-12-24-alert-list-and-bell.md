### Parent app — the bell, the order of the alerts and "reviewed" are right (#1971, #1972, #1973, #1905, #1908)
- The bell counts what arrived since the parent last opened Alerts. It no longer counts twice when more than 50 alerts are unread, and an unread list that arrives before or after the page neither brings old alerts back nor hides a new one.
- A setup problem that comes back now rings the bell once and moves to the top of the list, also when the parent had marked the earlier one as read or dismissed it. A resent notification does neither.
- Alerts with the same time keep one order.
- Answering "Was OSRA right to flag this?" also reviews the alert once Undo has passed. For chat and gaming alerts "Reviewed" appears only after the server has confirmed it. When it fails the screen says why: another message was flagged, the alert changed, no permission, no connection, too many requests or a server error. Retry never sends the answer again. When another message was flagged, "See message" goes to it, and the notice stays on the screen while it loads.
- "Mark all as reviewed" on Home, and the alert list on a child's page, keep a chat group that got another message in the meantime.
- An answer is always about the newest flagged message, and only when that message is on the screen. If it cannot be shown, its place says so and older messages stay below it.
- A long message preview is cut between whole characters, never inside an emoji, an accented letter or a hidden-number mark.
- Server and app work with older versions of each other. Not yet checked on a phone.
