### Security — production's API can get no direct route to the internet (#637, #1963)
- New production setting `closed_exit`: the API's subnets lose their internet route, AWS is reached privately, and a
  small exit service of our own opens connections only to the exact Google and Apple hosts that notifications need.
- Until it is on, the production API still stops on 2 January 2027 at 23:59 UAE. Staging is unchanged.
