import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_kiosk/model/idle_config.dart';
import 'package:simple_kiosk/widget/idle_gate.dart';
import 'package:simple_kiosk/widget/idle_overlay.dart';

void main() {
  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('100 rapid $kind taps dismiss idle once', (tester) async {
      var wakes = 0;
      await tester.pumpWidget(MaterialApp(
          home: IdleGate(
        config: const IdleConfig(
            enabled: true,
            startOnLaunch: true,
            timeoutSec: 3600,
            modes: [IdleMode.image],
            image: 'assets/icons/languages/kr.png'),
        onWake: () => wakes++,
        child: const ColoredBox(color: Colors.white),
      )));
      for (var i = 0; i < 100; i++) {
        await tester.tapAt(const Offset(400, 300), kind: kind);
      }
      await tester.pump();
      expect(wakes, 1);
      expect(find.byType(IdleOverlay), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  for (final transition in [
    SlideshowTransition.none,
    SlideshowTransition.fade
  ]) {
    testWidgets('rapid image swipes with $transition remain responsive',
        (tester) async {
      var dismissed = 0;
      await tester.pumpWidget(MaterialApp(
          home: IdleOverlay(
        config: IdleConfig(
            enabled: true,
            modes: const [IdleMode.slideshow],
            slideshow: SlideshowConfig(
                intervalSec: 60,
                transition: transition,
                images: const [
                  'assets/icons/languages/kr.png',
                  'assets/icons/languages/en-us-gb.png'
                ])),
        onDismiss: () => dismissed++,
      )));
      for (var i = 0; i < 4; i++) {
        await tester.dragFrom(const Offset(400, 300), const Offset(-160, 0));
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.tapAt(const Offset(400, 300));
      await tester.pump();
      expect(dismissed, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
