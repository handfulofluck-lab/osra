### Security — a small size limit on messages sent to the live connection (#637)
- The server reads nothing that a client sends on `/v1/ws`, and the parent app sends nothing. A message over
  1 KB now closes that one connection (code 1009); before, the library allowed 100 MB.
