### Windows — connecting a computer works for every account (#623)
- `OSRA.exe` accepts only the installed service that runs as SYSTEM. Without administrator rights it could not tell that, so
  it refused the real service: the computer could not be connected, and a lock did not reach the person. Two causes:
  - The service now names SYSTEM as the owner of its pipe, which is what `OSRA.exe` reads when it may not look at the process.
  - Where Windows refuses the list of drive letters, `OSRA.exe` finds the drive of the service's program by its root folder. It opens fixed drives only.
- What `OSRA.exe` asks for is unchanged: session 0, SYSTEM, and exactly the installed program.
- A refusal is in the log once, and again only after a connection that worked. It says what was seen without naming a person.
- New test in every full Windows run: a person without administrator rights connects the computer, names the child's
  account, sends an SOS, and the phone locks it.
  The test of the pipe alone also runs once as a standard account.
