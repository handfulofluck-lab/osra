### OSRA Kids for Android — no crash at the first start after installing (#741)
- On a new install the app could close once at its first start: one part read the settings file at the moment another
  part created it, and the settings library (DataStore 1.1.1) treated that as an error. Nothing in the app deletes the file.
- DataStore is now 1.1.3, which reads the file again in that case. A test holds a read at that moment and fails on 1.1.1.
