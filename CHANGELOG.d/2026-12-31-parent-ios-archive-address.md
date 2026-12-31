### Parent app on iPhone: a store build stops without an https:// server address (#633)
- `ios/build-with-maps.sh ipa` needs exactly one `--dart-define=API_BASE=https://…`. It stops when the address is
  missing, is not `https://`, is given twice or stands in a defines file, and prints the address it accepted, never one it refused.
- The Android store build already had this check.
