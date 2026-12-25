### Child agent — a row for the same old position again and again (#1867)
- For more than two hours Android answers every request with the position it already gave. The position goes up once, the
  phone asks again after 5, 10, 20 and then every 30 minutes, and a new one goes up at the next tick. Test only.
