### API tests — distinguish generated IDs from personal information (#2528)
- The restore test now checks each record and its hash chain before looking for a birth year in its contents. The account deletion test checks for phone hints outside the exact token fields.
- Both original checks failed on synthetic digit collisions. All 14 isolated controls passed locally. Database integration is checked separately in CI.
