import 'package:connectivity_plus/connectivity_plus.dart';

/// Internet reachability only. The sync engine still probes the backend
/// because "Wi-Fi connected" does not mean the Django server is reachable.
abstract class ConnectivityService {
  Stream<bool> get onlineChanges;
  Future<bool> isOnline();
}

class PlatformConnectivityService implements ConnectivityService {
  PlatformConnectivityService({Connectivity? connectivity})
    : _connectivity = connectivity ?? Connectivity();

  final Connectivity _connectivity;

  @override
  Stream<bool> get onlineChanges => _connectivity.onConnectivityChanged
      .map((results) => !results.contains(ConnectivityResult.none))
      .distinct();

  @override
  Future<bool> isOnline() async {
    try {
      final results = await _connectivity.checkConnectivity();
      return !results.contains(ConnectivityResult.none);
    } catch (_) {
      // The plugin is unavailable (for example in a unit test). Treat the
      // device as connected and let the backend probe decide.
      return true;
    }
  }
}
