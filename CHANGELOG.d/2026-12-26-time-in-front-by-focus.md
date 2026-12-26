### Child Android tests: the time a blocked app is in front ends when it loses the focus
- The row that opens a blocked app again measured up to the app's pause. On a slow emulator the focus can come after
  the pause, and then the row found no end. The limit stays, a missing end stays red, and a failure prints the focus lines.
