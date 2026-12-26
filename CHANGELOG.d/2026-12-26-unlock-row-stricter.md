### Child Android tests: after an unlock no lock page may come back
- The unlock row looked for the lock page at one single moment. It now waits until the old page has stopped, then watches
  for three seconds that no new one starts, and writes down every start and stop. A planted page shows that it notices.
