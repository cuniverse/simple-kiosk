import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_kiosk/service/idle_video_disposal.dart';

void main() {
  test('native player releases finish before the next release starts',
      () async {
    final queue = IdleVideoDisposal();
    final first = Completer<void>();
    final events = <String>[];
    queue.enqueue(() async {
      events.add('first started');
      await first.future;
      events.add('first finished');
    });
    queue.enqueue(() async => events.add('second started'));
    await Future<void>.delayed(Duration.zero);
    expect(events, ['first started']);
    first.complete();
    await queue.ready;
    expect(events, ['first started', 'first finished', 'second started']);
  });

  test('a failed release does not block later playback requests', () async {
    final queue = IdleVideoDisposal();
    final oldGeneration = queue.generation;
    var released = false;
    queue.enqueue(() async => throw StateError('native release failed'));
    queue.invalidate();
    queue.enqueue(() async {
      released = true;
    });
    await queue.ready;
    expect(queue.generation, isNot(oldGeneration));
    expect(released, isTrue);
  });
}
