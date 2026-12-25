### Security — on the live server only listed addresses can create an account (#637)
- New setting `SIGNUP_ALLOWED_SHA256`: the digests of the addresses that may sign up, or `open`. Production refuses to
  deploy without it. Staging and development stay open. Accounts that exist keep signing in.
