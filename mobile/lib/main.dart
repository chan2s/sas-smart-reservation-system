import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'features/offline/background_sync.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Best-effort OS scheduling. Startup never waits for it; in-app triggers
  // (startup, resume, connectivity) remain the primary sync path.
  unawaited(initializeBackgroundSync());
  runApp(const ProviderScope(child: GsoReserveApp()));
}
