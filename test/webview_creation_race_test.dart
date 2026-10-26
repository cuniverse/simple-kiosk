// ignore_for_file: implementation_imports, depend_on_referenced_packages
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_inappwebview_windows/src/in_app_webview/custom_platform_view.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel =
      MethodChannel('com.pichillilorenzo/flutter_inappwebview_manager');

  tearDown(() =>
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

  testWidgets(
      'a removed WebView releases late native creation without callbacks',
      (tester) async {
    final created = Completer<int>();
    final disposed = <int>[];
    var callbacks = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      if (call.method == 'createInAppWebView') return created.future;
      if (call.method == 'dispose') disposed.add(call.arguments['id'] as int);
      return null;
    });
    await tester.pumpWidget(MaterialApp(
        home: CustomPlatformView(
      creationParams: const <String, dynamic>{},
      onPlatformViewCreated: (_) => callbacks++,
    )));
    await tester.pumpWidget(const SizedBox.shrink());
    created.complete(42);
    await tester.pump();
    await tester.pump();
    expect(callbacks, 0);
    expect(disposed, [42]);
    expect(tester.takeException(), isNull);
  });

  test('failed creation unblocks disposal instead of retaining a pending view',
      () async {
    final created = Completer<int>();
    binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) => created.future);
    final controller = CustomPlatformViewController();
    final initializing = controller.initialize();
    final expectedFailure =
        expectLater(initializing, throwsA(isA<PlatformException>()));
    final disposing = controller.dispose();
    created.completeError(PlatformException(code: 'creation-failed'));
    await expectedFailure;
    await disposing.timeout(const Duration(seconds: 1));
    await controller.dispose();
  });
}
