import 'dart:async';

import 'app_logger.dart';

/// Wait for old native players to release before creating another one. A stale
/// request must not create a player after more swipes or widget disposal.
class IdleVideoDisposal {
  int generation = 0;
  Future<void> ready = Future<void>.value();

  void invalidate() => generation++;

  void enqueue(Future<void> Function() release) {
    ready = ready
        .then((_) => release().timeout(const Duration(seconds: 5)))
        .catchError((Object error) {
      AppLogger.warning(LogCategory.app, 'Idle video release failed: $error');
    });
  }
}
