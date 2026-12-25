import 'package:timezone/data/latest_all.dart' as tz_data;

bool _initialized = false;

/// Initializes the full IANA timezone database once for every consumer
/// (family calendar refresh and restart-alert formatting). The reduced
/// `latest.dart` data omits several selectable zones, and re-initializing it
/// overwrites the global database, so both callers share this single full
/// initializer regardless of call order.
void ensureTimeZoneDatabaseInitialized() {
  if (_initialized) return;
  tz_data.initializeTimeZones();
  _initialized = true;
}
