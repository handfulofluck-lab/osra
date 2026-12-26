### CI: uploads to Google Play need no stored key and work only from main (#741)
- `play-upload.yml` signs in to Google with a proof from GitHub instead of a key. Google accepts only this repository,
  `main`, the `play-publish` environment and this workflow, and the access ends after 15 minutes.
- A run on an older branch gets no access, whatever its copy of the workflow says.
- When the sign-in is refused, the upload stops with the step and the reason before anything is sent.
- A bundle goes to Google Play only from a green build that `main` itself made, and a failed upload never leaves a
  temporary edit open (#741).
