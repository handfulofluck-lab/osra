### CI: the Google Play upload key belongs to main only (#741)
- `play-upload.yml` reads the key from the `play-publish` environment, which accepts only `main`. A run started on
  an older branch gets no key, whatever its copy of the workflow says.
- Without a key the upload stops with a clear message before anything is sent.
