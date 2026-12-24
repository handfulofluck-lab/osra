### AI engine: long messages are read in parts (#1981)
- Our own models now read a long message in overlapping parts, the first part and then the newest ones, and the highest score per category counts. Short messages give the same result as before.
- Reading stops early enough to answer in time. The answer says how many parts were read (`parts_read`, `parts_total`), and the engine logs these two numbers when some are left out, never the text.
- One text can now have 16,000 characters, the same number for every script. The test mode with fixed sample texts keeps its small limit.
