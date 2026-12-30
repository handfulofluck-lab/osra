### AI engine: a long SMS can also be read sentence by sentence, off for every language (#2587)
- The engine cuts a text at line breaks only, so an SMS written in one go is read as one. `PART_SENTENCES` can now also cut it at sentence ends, one language at a time. The table is empty: every text is read exactly as before until a measurement gives a value.
