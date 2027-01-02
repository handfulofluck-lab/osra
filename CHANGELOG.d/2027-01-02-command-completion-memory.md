### Android remembers completed parent commands (osra-security#301)
- Repeated Lock, Unlock or Resume commands are confirmed without applying their effect again, including after a restart or a later local relock. The completion history grows until unpairing. Local validation: Play 3,450 and Full 3,544 JVM tests, with focused receipt, storage-failure and 428-release cases.
