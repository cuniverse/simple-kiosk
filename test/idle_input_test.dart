import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_kiosk/model/idle_config.dart';
import 'package:simple_kiosk/widget/idle_gate.dart';
import 'package:simple_kiosk/widget/idle_input_layer.dart';
import 'package:simple_kiosk/widget/idle_overlay.dart';

const _center = Offset(400, 300);

IdleConfig _idleConfig(
  List<String> modes, {
  int images = 1,
  bool startOnLaunch = true,
  int timeoutSec = 3600,
}) =>
    IdleConfig.fromJson({
      'enabled': true,
      'startOnLaunch': startOnLaunch,
      'timeoutSec': timeoutSec,
      'modes': modes,
      'slideshow': {
        'images': [
          'assets/icons/app_icon.png',
          for (var i = 1; i < images; i++) 'assets/idle/missing_$i.png',
        ],
        'intervalSec': 3600,
      },
      'gallery': {'url': 'https://example.com/gallery'},
    });

/// 가로 [dx], 세로 [dy]만큼 [steps]번에 나눠 움직인 뒤 손을 뗀다. 속도 계산에
/// 쓰이도록 이벤트마다 타임스탬프를 준다.
Future<void> _drag(
  WidgetTester tester,
  Offset total, {
  int steps = 8,
  Duration stepInterval = const Duration(milliseconds: 16),
}) async {
  final gesture =
      await tester.startGesture(_center, kind: PointerDeviceKind.touch);
  for (var i = 1; i <= steps; i++) {
    await tester.pump(stepInterval);
    await gesture.moveBy(total / steps.toDouble(), timeStamp: stepInterval * i);
  }
  await tester.pump(stepInterval);
  await gesture.up(timeStamp: stepInterval * (steps + 1));
  await tester.pump();
}

void _inputLayerTests() {
  // 구성 이름 → (모드, 슬라이드 수). 갤러리는 테스트에서 로드 실패 화면이 된다.
  final setups = <String, (List<String>, int)>{
    'slideshow x1': (['slideshow'], 1),
    'slideshow x2': (['slideshow'], 2),
    'gallery': (['gallery'], 1),
    'mixed': (['slideshow', 'gallery'], 2),
  };

  for (final setup in setups.entries) {
    group('${setup.key} input', () {
      late int wakes;
      late int recoveries;

      Future<void> pumpIdle(WidgetTester tester) async {
        wakes = 0;
        recoveries = 0;
        await tester.pumpWidget(MaterialApp(
          home: IdleGate(
            config: _idleConfig(setup.value.$1, images: setup.value.$2),
            onWake: () => wakes++,
            onInputRecovered: () => recoveries++,
            child: const SizedBox.expand(),
          ),
        ));
        // 무응답 감시가 켜진 뒤의 동작을 검증한다.
        await tester.pump(IdleGate.inputWatchSettleDelay * 2);
        expect(find.byType(IdleOverlay), findsOneWidget);
      }

      Future<void> expectWokenByInput(WidgetTester tester) async {
        expect(wakes, 1);
        expect(find.byType(IdleOverlay), findsNothing);
        // 감시의 강제 복구가 아니라 입력 판정으로 해제돼야 한다.
        await tester.pump(IdleGate.contactGrace * 2);
        expect(wakes, 1);
        expect(recoveries, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      }

      testWidgets('a stuck pointer does not block a later tap', (tester) async {
        await pumpIdle(tester);
        await tester.startGesture(const Offset(100, 100),
            kind: PointerDeviceKind.touch, pointer: 7);
        await tester.pump(const Duration(milliseconds: 100));
        final tap = await tester.startGesture(_center,
            kind: PointerDeviceKind.touch, pointer: 8);
        await tester.pump(const Duration(milliseconds: 50));
        await tap.up();
        await tester.pump();
        await expectWokenByInput(tester);
      });

      testWidgets('a touch whose UP is lost wakes after the hold delay',
          (tester) async {
        await pumpIdle(tester);
        await tester.startGesture(_center, kind: PointerDeviceKind.touch);
        await tester.pump(IdleInputLayer.holdDismissDelay ~/ 2);
        expect(wakes, 0);
        await tester.pump(IdleInputLayer.holdDismissDelay);
        await expectWokenByInput(tester);
      });

      testWidgets('a cancelled touch wakes', (tester) async {
        await pumpIdle(tester);
        final gesture =
            await tester.startGesture(_center, kind: PointerDeviceKind.touch);
        await tester.pump(const Duration(milliseconds: 80));
        await gesture.cancel();
        await tester.pump();
        await expectWokenByInput(tester);
      });

      testWidgets('a fast short skid wakes instead of changing the slide',
          (tester) async {
        await pumpIdle(tester);
        // 25px를 40ms에 이동: 속도는 빠르지만 스와이프 거리에 못 미친다.
        await _drag(tester, const Offset(25, 0),
            steps: 5, stepInterval: const Duration(milliseconds: 8));
        await expectWokenByInput(tester);
      });

      testWidgets('a mostly vertical drag wakes', (tester) async {
        await pumpIdle(tester);
        await _drag(tester, const Offset(45, 200));
        await expectWokenByInput(tester);
      });

      testWidgets('two fingers released together wake once', (tester) async {
        await pumpIdle(tester);
        final first = await tester.startGesture(_center,
            kind: PointerDeviceKind.touch, pointer: 1);
        final second = await tester.startGesture(_center + const Offset(50, 10),
            kind: PointerDeviceKind.touch, pointer: 2);
        await tester.pump(const Duration(milliseconds: 80));
        await first.up();
        await second.up();
        await tester.pump();
        await expectWokenByInput(tester);
      });

      final canNavigate = setup.key == 'slideshow x2' || setup.key == 'mixed';
      testWidgets(
          canNavigate
              ? 'a horizontal swipe changes the slide without waking'
              : 'a horizontal swipe with nothing to show wakes',
          (tester) async {
        await pumpIdle(tester);
        await _drag(tester, const Offset(-80, 0));
        if (!canNavigate) {
          await expectWokenByInput(tester);
          return;
        }
        // 정상 스와이프를 감시가 무응답으로 오인해 강제 해제하면 안 된다.
        await tester.pump(IdleGate.contactGrace * 2);
        expect(wakes, 0);
        expect(recoveries, 0);
        expect(find.byType(IdleOverlay), findsOneWidget);
        await tester.tapAt(_center);
        await tester.pump();
        expect(wakes, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    });
  }
}

void _watchdogTests() {
  group('idle input watchdog', () {
    testWidgets('forces a wake when a touch never reaches the screen saver',
        (tester) async {
      // 화면 보호기 진입 전에 눌린 포인터는 화면 보호기를 히트 테스트하지 않는다.
      // UP이 유실됐다가 뒤늦게 도착하는 엔진 상태를 재현한다.
      final controller = IdleGateController();
      var wakes = 0;
      var recoveries = 0;
      await tester.pumpWidget(MaterialApp(
        home: IdleGate(
          config: _idleConfig(['slideshow'], startOnLaunch: false),
          controller: controller,
          onWake: () => wakes++,
          onInputRecovered: () => recoveries++,
          child: const SizedBox.expand(),
        ),
      ));
      final stale =
          await tester.startGesture(_center, kind: PointerDeviceKind.touch);
      controller.enterIdle();
      await tester.pump(IdleGate.inputWatchSettleDelay * 2);
      expect(find.byType(IdleOverlay), findsOneWidget);

      await stale.up();
      await tester.pump(IdleGate.releaseGrace ~/ 2);
      expect(wakes, 0);
      await tester.pump(IdleGate.releaseGrace);
      expect(wakes, 1);
      expect(recoveries, 1);
      expect(find.byType(IdleOverlay), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('ignores the release of the tap that entered the screen saver',
        (tester) async {
      final controller = IdleGateController();
      var recoveries = 0;
      await tester.pumpWidget(MaterialApp(
        home: IdleGate(
          config: _idleConfig(['slideshow'], startOnLaunch: false),
          controller: controller,
          onInputRecovered: () => recoveries++,
          child: Center(
            child: ElevatedButton(
              onPressed: controller.enterIdle,
              child: const Text('화면 보호기'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('화면 보호기'));
      await tester.pump();
      expect(find.byType(IdleOverlay), findsOneWidget);
      await tester.pump(IdleGate.contactGrace * 2);
      expect(find.byType(IdleOverlay), findsOneWidget);
      expect(recoveries, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('touches on a dialog count as user activity', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: IdleGate(
          config:
              _idleConfig(['slideshow'], startOnLaunch: false, timeoutSec: 2),
          child: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const AlertDialog(content: Text('작업 중')),
                ),
                child: const Text('열기'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('열기'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(find.text('작업 중'));
        await tester.pump();
      }
      expect(find.byType(IdleOverlay), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

void main() {
  _inputLayerTests();
  _watchdogTests();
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
