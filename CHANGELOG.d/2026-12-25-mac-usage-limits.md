### Mac: usage and daily limits per app (#628, #663)
- The parent gets the minutes per app on the child's Mac, by day. Only the app's identifier and whole minutes are sent.
- An app whose daily minutes are used up is closed. The child reads why and first gets 20 seconds to save.
- Minutes counted offline are kept for up to 29 days and count once. Without consent or a pairing they are deleted.
- The parent app warns when the child's account on the Mac is an administrator.
- `screen_time` is still reported `unavailable` until the rows on the test Mac pass.
