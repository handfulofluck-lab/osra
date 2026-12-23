### Security — production can look up only the names it needs (#1963, #637)
- The production network resolves only a reviewed list of names (push, Play billing, mail and the AWS services the
  tasks start from). Every other name is refused, logged and raises an alarm. Staging is unchanged.
- ADR-0077 D1 records what this does not stop, and a proposed end date. It waits for Ahmed's ruling.
