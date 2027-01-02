### Parent app: a build with the Family plan screen on takes exactly one server address (#620)
- An Android store build with `OSRA_PLAN` on, and every iPhone `ipa`, stops unless `https://api.osratech.com` is its
  only server address. Before, an Android store build passed with a second address beside the live one.
- The screen stays off, so nothing changes for parents.
