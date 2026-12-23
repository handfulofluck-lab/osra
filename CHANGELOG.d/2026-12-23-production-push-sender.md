### Security — production's API can get no direct route to the internet (#637, #1963)
- New production setting `closed_exit`: the API's subnets lose their internet route and AWS is reached privately. A
  small service of our own sends the push messages. It accepts only messages that OSRA builds, and it holds the push
  keys, so the API holds none.
- Until it is on, the production API still stops on 2 January 2027 at 23:59 UAE. Staging is unchanged.
