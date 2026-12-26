### Hosting — a stored production value older than its rule is found before a start
- `up.sh` compares the dates of production's stored values with `lib/secret-dates.sh` before it plans or applies the
  service, and refuses when one is older than the rule it must follow. It reads names and dates, never a value.
- The runbook now asks for two one-off proofs before the first start: the verified database connection, and the server
  itself answering its health questions from inside.
- Why: on 26 December the first live start was refused by the start-up check, because the stored database address was
  three days older than the certificate rule. Nothing was reachable and no data was touched.
