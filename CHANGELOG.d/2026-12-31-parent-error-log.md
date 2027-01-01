### Parent app — technical error details are written in debug builds only (#632, #633)
- The app's helper for technical errors writes to the phone's log in a debug build only. A build from a store writes
  nothing there. One test holds the condition and the list of places that may write to the log.
