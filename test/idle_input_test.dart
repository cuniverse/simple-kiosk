import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_kiosk/model/idle_config.dart';
import 'package:simple_kiosk/widget/idle_gate.dart';
import 'package:simple_kiosk/widget/idle_overlay.dart';

void main() {
  for (final mode in [IdleMode.slideshow, IdleMode.gallery]) {
    for (final movement in [const Offset(30, 0), const Offset(0, 45)]) {
      testWidgets('$mode wakes after slow small or vertical movement $movement',
          (tester) async {
        var wakes = 0;
        await tester.pumpWidget(MaterialApp(
          home: IdleGate(
            config: IdleConfig.fromJson({
              'enabled': true,
              'startOnLaunch': true,
              'modes': [mode.name],
              'slideshow': {
                'images': ['assets/icons/app_icon.png']
              },
              'gallery': {'url': 'https://example.com/gallery'},
            }),
            onWake: () => wakes++,
            child: const SizedBox.expand(),
          ),
        ));
        final gesture = await tester.startGesture(
          const Offset(400, 300),
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 300));
        await gesture.moveBy(movement);
        await tester.pump(const Duration(milliseconds: 300));
        await gesture.up();
        await tester.pump();
        expect(wakes, 1);
        expect(find.byType(IdleOverlay), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
    for (final mode in [IdleMode.slideshow, IdleMode.gallery]) {
      testWidgets('$mode wakes on $kind input', (tester) async {
        var wakeCount = 0;
        await tester.pumpWidget(MaterialApp(
          home: IdleGate(
            config: IdleConfig.fromJson({
              'enabled': true,
              'startOnLaunch': true,
              'modes': [mode.name],
              'slideshow': {
                'images': ['assets/icons/app_icon.png'],
              },
              'gallery': {'url': 'https://example.com/gallery'},
            }),
            onWake: () => wakeCount++,
            child: const Center(child: Text('Awake')),
          ),
        ));
        expect(find.byType(IdleOverlay), findsOneWidget);
        await tester.tapAt(const Offset(400, 300), kind: kind);
        await tester.pump();
        expect(wakeCount, 1);
        expect(find.byType(IdleOverlay), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
