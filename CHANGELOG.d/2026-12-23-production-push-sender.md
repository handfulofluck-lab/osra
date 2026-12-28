### Security — production's API can get no direct route to the internet (#637, #1963)
- New production setting `closed_exit`: the API's subnets lose their internet route and AWS is reached privately. A
  small service of our own sends the push messages. It accepts only messages that OSRA builds, and it holds the push
  keys, so the API holds none.
- Direct attempts to leave, refused requests and unusual push volume are logged and ring.
- A push message without an entry in the list is now refused in every environment, not only in production.
- Until the setting is on, the production API still stops on 2 January 2027 at 23:59 UAE.
