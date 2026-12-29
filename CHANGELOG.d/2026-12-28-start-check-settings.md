### Changed

- The API refuses to start in production when the sign-in secret has fewer than 32 characters, or when the
  database address or the service credential is missing. Before, it started and failed later, one request at a
  time. Staging and the load test have no service credential and still start without one. (#637)
