### OSRA Kids for Google Play: a store file without the live server address is refused (#630)
- A release build without `OSRA_API_BASE` used to succeed, and the app then asked the child to type a server address.
- The Android build now reads the finished store file and stops unless it carries exactly `https://api.osratech.com`. The
  debug file, which never has a built-in address, runs through the same check first and must be refused.
- "Play upload" checks the same file once more before it is sent.
