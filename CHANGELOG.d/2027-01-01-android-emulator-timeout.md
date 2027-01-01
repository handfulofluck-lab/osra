### Android Kids CI — allow slower emulator runs to finish (#741)

- Raise the emulator job limit from 45 to 75 minutes. The run on #2688 took 59 minutes and 31 seconds. Workflow checks passed locally. The hosted run on this change still needs verification.
