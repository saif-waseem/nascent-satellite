import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

// An interface is only a hint. Reads also need deadlines on a dead router.
final networkAvailableProvider = NotifierProvider<NetworkAvailable, bool>(
  NetworkAvailable.new,
);

class NetworkAvailable extends Notifier<bool> {
  @override
  bool build() {
    final connectivity = Connectivity();
    var receivedEvent = false;
    void update(List<ConnectivityResult> results) {
      if (ref.mounted) state = results.any((r) => r != ConnectivityResult.none);
    }

    final sub = connectivity.onConnectivityChanged.listen(
      (results) {
        receivedEvent = true;
        update(results);
      },
      onError: (_) {
        if (ref.mounted) state = true;
      },
    );
    ref.onDispose(sub.cancel);
    unawaited(
      connectivity.checkConnectivity().then((results) {
        if (!receivedEvent) update(results);
      }, onError: (_) {}),
    );
    return true;
  }
}
