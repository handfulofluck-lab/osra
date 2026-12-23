### Security — production's API holds no push key (#637)
- Behind `closed_exit`, the small exit service sends the push messages itself and opens no connections for others. It
  accepts only messages that OSRA builds, and it holds the push keys, so the API holds none. Staging is unchanged.
