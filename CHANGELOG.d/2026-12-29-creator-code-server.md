### Server: which YouTuber's code a family used, switched off
- `CREATOR_CODES` lists the codes we give out. While it is empty nothing is asked and nothing is saved. Production refuses
  it until the privacy text that names these codes is signed and online (#2484).
- A parent can send a code at sign-up (`creatorCode`), or the family owner later (`POST /v1/family/creator-code`). Only a
  code on the list is saved, with the date, and the first one counts. It gives no discount and changes nothing about protection.
- Migration 0108 adds two empty columns to the family. The code is in the family's data export and is deleted with the family.
