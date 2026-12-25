### AI engine: long messages are read in parts (#1981)
- Our own models now read a text twice: its start in one go, as before, and then line by line from the newest line backwards. Neighbouring short lines share a part, and each language has its own part size. A very long line is read in overlapping parts. The highest score per category counts. One line that fits gives the same result as before.
- Reading stops early enough to answer in time. The answer says how many parts were read (`parts_read`, `parts_total`), and the engine logs these two numbers when some are left out, never the text.
- One text can now have 16,000 characters, the same number for every script. The test mode with fixed sample texts keeps its small limit.
