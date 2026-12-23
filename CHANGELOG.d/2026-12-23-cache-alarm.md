### Operations — production has an alarm on the API's cache

- Every API task checks twice a minute that it can write to the cache and logs the result. A new production alarm rings
  after three bad minutes, and also when the reports stop. It rings too when the API is scaled to zero on purpose.
