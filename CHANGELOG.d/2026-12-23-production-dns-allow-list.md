### Security — production can look up only the names it needs (#1963, #637)
- The production network resolves only a reviewed list of names (push, mail and the AWS services the tasks start
  from). Every other name is refused, logged and raises an alarm. Staging is unchanged.
- This covers the team's proof with synthetic text only. The production API stops by itself on 2 January 2027 at
  23:59 UAE, and ADR-0077 D1 records what stays open until then.
