### Parent app — a choice on Social is not lost, and "saved" means saved (#2550)
- Leaving Social with unsaved choices now asks "Leave without saving?", as the Rules page does. That covers the
  system's Back, the arrow, and in the child's page also another tab, by a tap or a swipe.
- "Save monitoring" and "Save allowlist" can be tapped only while something is changed. A choice put back to its
  stored value is not a change.
- The page holds the choices, so they stay when a part of it is built anew. Scrolling past a long list of concerns and
  back was enough to lose one.
- The page no longer jumps after a save, which could take "Monitoring saved" off the screen at once.
- "Monitoring saved" and "Allowlist saved" appear only when the server's answer holds the chosen values. Otherwise the
  choices stay and the parent can try again.
- A phone number still in the field is saved with the list instead of being dropped.
- The digest preferences had the same fault and work the same way now.
