import 'package:flutter/material.dart';

/// The one messenger the app shows snackbars through, so a layer with no `BuildContext` — the owner-presence
/// gate answering a refused prompt — can speak without inventing its own overlay (#742).
final GlobalKey<ScaffoldMessengerState> appMessengerKey =
    GlobalKey<ScaffoldMessengerState>();
