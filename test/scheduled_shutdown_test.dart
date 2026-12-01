import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:simple_kiosk/model/admin_api_settings.dart';
import 'package:simple_kiosk/model/scheduled_shutdown_config.dart';
import 'package:simple_kiosk/service/admin_api_controller.dart';
import 'package:simple_kiosk/service/admin_api_settings_store.dart';
import 'package:simple_kiosk/service/admin_pin_store.dart';
import 'package:simple_kiosk/service/configuration_backup_service.dart';
import 'package:simple_kiosk/service/exdata_file_service.dart';
import 'package:simple_kiosk/service/mdns_service_controller.dart';
import 'package:simple_kiosk/service/menu_config_loader.dart';
import 'package:simple_kiosk/service/scheduled_shutdown_service.dart';
import 'package:simple_kiosk/service/ui_theme_service.dart';

class _NoopMdnsPublisher implements MdnsPublisher {
  @override
  bool running = false;

  @override
  Future<void> start({required String hostname, required int port}) async {
    running = true;
  }

  @override
  Future<void> stop() async {
    running = false;
  }
}

void main() {
  group('ScheduledShutdownConfig', () {
    test('parses defaults and valid HH:mm times', () {
      final defaults = ScheduledShutdownConfig.fromJson(null);
      expect(defaults.enabled, isFalse);
      expect(defaults.time, '22:00');
      expect(defaults.hour, 22);
      expect(defaults.minute, 0);

      final midnight = ScheduledShutdownConfig.fromJson({
        'enabled': true,
        'time': ' 00:00 ',
      });
      expect(midnight.enabled, isTrue);
      expect(midnight.time, '00:00');
      expect(midnight.hour, 0);
      expect(midnight.minute, 0);

      final lateNight = ScheduledShutdownConfig.fromJson({
        'enabled': true,
        'time': '23:59',
      });
      expect(lateNight.hour, 23);
      expect(lateNight.minute, 59);
      expect(lateNight.toJson(), {'enabled': true, 'time': '23:59'});
    });

    test('rejects invalid types and invalid HH:mm values', () {
      for (final invalid in [
        'invalid',
        {'enabled': 'yes'},
        {'enabled': true, 'time': 2200},
        {'enabled': true, 'time': ''},
        {'enabled': true, 'time': '9:30'},
        {'enabled': true, 'time': '24:00'},
        {'enabled': true, 'time': '22:60'},
        {'enabled': false, 'time': 'not-a-time'},
      ]) {
        expect(
          () => ScheduledShutdownConfig.fromJson(invalid),
          throwsFormatException,
          reason: '$invalid',
        );
      }
    });

    test('integrates with menu.defaults.json, override storage, and backup',
        () async {
      final defaultsJson = jsonDecode(
        File('assets/config/menu.defaults.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final parsedDefaults = MenuConfigLoader.parse(defaultsJson);
      expect(parsedDefaults.scheduledShutdown.enabled, isFalse);
      expect(parsedDefaults.scheduledShutdown.time, '22:00');

      final directory =
          await Directory.systemTemp.createTemp('scheduled-shutdown-config-');
      addTearDown(() => directory.delete(recursive: true));
      final overrideFile =
          File('${directory.path}${Platform.pathSeparator}menu.override.json');
      final loader = MenuConfigLoader(
        overridePath: overrideFile.path,
        defaultsReader: () async => {...defaultsJson}..remove('uiTheme'),
      );

      final updated =
          jsonDecode(jsonEncode(defaultsJson)) as Map<String, dynamic>;
      updated.remove('uiTheme');
      updated['scheduledShutdown'] = {'enabled': true, 'time': '21:30'};
      await loader.saveOverride(updated);

      final savedOverride =
          jsonDecode(await overrideFile.readAsString()) as Map<String, dynamic>;
      expect(savedOverride, {
        'schemaVersion': 2,
        'scheduledShutdown': {'enabled': true, 'time': '21:30'},
      });

      final effective = await loader.readEffective();
      final config = MenuConfigLoader.parse(effective);
      expect(config.scheduledShutdown.enabled, isTrue);
      expect(config.scheduledShutdown.time, '21:30');

      final backupService = ConfigurationBackupService(
        menuLoader: loader,
        adminApiSettingsStore: AdminApiSettingsStore(
          file:
              File('${directory.path}${Platform.pathSeparator}admin-api.json'),
        ),
      );
      final exported = await backupService.export();
      expect(
        (exported['menu'] as Map<String, dynamic>)['scheduledShutdown'],
        {'enabled': true, 'time': '21:30'},
      );
    });
  });

  group('ScheduledShutdownService', () {
    test('does nothing when disabled or unsupported', () async {
      var now = DateTime(2026, 12, 1, 22, 0);
      final calls = <String>[];

      final disabled = ScheduledShutdownService(
        clock: () => now,
        shutdownComputer: (message) async => calls.add(message),
        supportedOverride: true,
        autoTimer: false,
      );
      disabled.attach(
        config: const ScheduledShutdownConfig(enabled: false, time: '22:00'),
      );
      expect(disabled.nextScheduledAt, isNull);
      expect(disabled.status()['enabled'], isFalse);
      expect(await disabled.checkNow(), isFalse);
      expect(calls, isEmpty);

      final unsupported = ScheduledShutdownService(
        clock: () => now,
        shutdownComputer: (message) async => calls.add(message),
        supportedOverride: false,
        autoTimer: false,
      );
      unsupported.attach(
        config: const ScheduledShutdownConfig(enabled: true, time: '22:00'),
      );
      expect(unsupported.nextScheduledAt, isNull);
      expect(unsupported.status()['supported'], isFalse);
      expect(await unsupported.checkNow(), isFalse);
      expect(calls, isEmpty);
    });

    test('triggers once at the scheduled daily time after flushing stats',
        () async {
      var now = DateTime(2026, 12, 1, 21, 59, 0);
      final events = <String>[];

      final service = ScheduledShutdownService(
        clock: () => now,
        beforeShutdown: () async => events.add('flush'),
        shutdownComputer: (message) async => events.add('shutdown:$message'),
        supportedOverride: true,
        autoTimer: false,
      );

      service.attach(
        config: const ScheduledShutdownConfig(enabled: true, time: '22:00'),
      );
      expect(service.nextScheduledAt, DateTime(2026, 12, 1, 22, 0));
      expect(service.status()['nextShutdownLocal'], '2026-12-01 22:00');
      expect(await service.checkNow(), isFalse);
      expect(events, isEmpty);

      now = DateTime(2026, 12, 1, 22, 0, 0);
      expect(await service.checkNow(), isTrue);
      expect(events, [
        'flush',
        'shutdown:예약 자동 종료 시각(22:00)이 되어 PC를 종료합니다.',
      ]);
      expect(service.lastTriggeredAt, DateTime(2026, 12, 1, 22, 0, 0));
      expect(service.nextScheduledAt, DateTime(2026, 12, 2, 22, 0));

      // 같은 날 동일 회차나 NTP 소폭 역행에도 중복 종료하지 않는다.
      now = DateTime(2026, 12, 1, 21, 59, 55);
      expect(await service.checkNow(), isFalse);
      now = DateTime(2026, 12, 1, 22, 0, 5);
      expect(await service.checkNow(), isFalse);
      expect(events.length, 2);

      // 다음 날 같은 시각이 되면 다시 종료를 요청한다.
      now = DateTime(2026, 12, 2, 22, 0, 0);
      expect(await service.checkNow(), isTrue);
      expect(events.length, 4);
      expect(service.nextScheduledAt, DateTime(2026, 12, 3, 22, 0));
    });

    test('schedules tomorrow when started at or after the shutdown time',
        () async {
      var now = DateTime(2026, 12, 1, 22, 0, 0);
      final calls = <String>[];
      final service = ScheduledShutdownService(
        clock: () => now,
        shutdownComputer: (message) async => calls.add(message),
        supportedOverride: true,
        autoTimer: false,
      );

      service.attach(
        config: const ScheduledShutdownConfig(enabled: true, time: '22:00'),
      );
      expect(service.nextScheduledAt, DateTime(2026, 12, 2, 22, 0));
      expect(await service.checkNow(), isFalse);
      expect(calls, isEmpty);

      now = DateTime(2026, 12, 31, 23, 30, 0);
      service.configure(
        const ScheduledShutdownConfig(enabled: true, time: '21:00'),
      );
      expect(service.nextScheduledAt, DateTime(2027, 1, 1, 21, 0));
    });

    test('triggers within grace window and skips stale missed schedules',
        () async {
      var now = DateTime(2026, 12, 1, 21, 50, 0);
      final calls = <String>[];
      final service = ScheduledShutdownService(
        clock: () => now,
        shutdownComputer: (message) async => calls.add(message),
        supportedOverride: true,
        maxMissedDelay: const Duration(minutes: 5),
        autoTimer: false,
      );

      service.attach(
        config: const ScheduledShutdownConfig(enabled: true, time: '22:00'),
      );

      // 2분 지연(허용 범위 내)은 정상 종료.
      now = DateTime(2026, 12, 1, 22, 2, 0);
      expect(await service.checkNow(), isTrue);
      expect(calls.length, 1);
      expect(service.nextScheduledAt, DateTime(2026, 12, 2, 22, 0));

      // 다음 날 PC가 절전에 들어갔다 아침 9시에 깨어난 경우(11시간 지연)는 건너뛴다.
      now = DateTime(2026, 12, 3, 9, 0, 0);
      expect(await service.checkNow(), isFalse);
      expect(calls.length, 1);
      expect(service.nextScheduledAt, DateTime(2026, 12, 3, 22, 0));
    });

    test('handles backward clock adjustments and same-day time updates',
        () async {
      var now = DateTime(2026, 12, 2, 8, 0, 0);
      final calls = <String>[];
      final service = ScheduledShutdownService(
        clock: () => now,
        shutdownComputer: (message) async => calls.add(message),
        supportedOverride: true,
        autoTimer: false,
      );

      service.attach(
        config: const ScheduledShutdownConfig(enabled: true, time: '22:00'),
      );
      expect(service.nextScheduledAt, DateTime(2026, 12, 2, 22, 0));

      // 시스템 시계가 전날 저녁으로 조정되면 전날 22:00으로 다시 맞춘다.
      now = DateTime(2026, 12, 1, 20, 0, 0);
      expect(await service.checkNow(), isFalse);
      expect(service.nextScheduledAt, DateTime(2026, 12, 1, 22, 0));

      // 전날 22:00에 실행된 뒤, 관리자가 같은 날 22:30으로 변경하면 새 시각은 실행된다.
      now = DateTime(2026, 12, 1, 22, 0, 0);
      expect(await service.checkNow(), isTrue);
      expect(calls.length, 1);

      now = DateTime(2026, 12, 1, 22, 5, 0);
      service.configure(
        const ScheduledShutdownConfig(enabled: true, time: '22:30'),
      );
      expect(service.nextScheduledAt, DateTime(2026, 12, 1, 22, 30));

      now = DateTime(2026, 12, 1, 22, 30, 0);
      expect(await service.checkNow(), isTrue);
      expect(calls.length, 2);
    });

    test('records shutdown errors without tight-looping and honors disable',
        () async {
      var now = DateTime(2026, 12, 1, 21, 59, 0);
      final flushCompleter = Completer<void>();
      var shutdownCalls = 0;

      final service = ScheduledShutdownService(
        clock: () => now,
        beforeShutdown: () => flushCompleter.future,
        shutdownComputer: (_) async {
          shutdownCalls++;
          throw StateError('권한 없음');
        },
        supportedOverride: true,
        autoTimer: false,
      );

      service.attach(
        config: const ScheduledShutdownConfig(enabled: true, time: '22:00'),
      );
      now = DateTime(2026, 12, 1, 22, 0, 0);
      final pending = service.checkNow();
      // flush 중 비활성화하면 shutdownComputer를 호출하지 않는다.
      service.configure(
        const ScheduledShutdownConfig(enabled: false, time: '22:00'),
      );
      flushCompleter.complete();
      expect(await pending, isFalse);
      expect(shutdownCalls, 0);

      // 오류 발생 시 lastError를 기록하고 다음 날로 넘긴다.
      final failingService = ScheduledShutdownService(
        clock: () => now,
        shutdownComputer: (_) async {
          shutdownCalls++;
          throw StateError('권한 없음');
        },
        supportedOverride: true,
        autoTimer: false,
      );
      now = DateTime(2026, 12, 1, 21, 59, 0);
      failingService.attach(
        config: const ScheduledShutdownConfig(enabled: true, time: '22:00'),
      );
      now = DateTime(2026, 12, 1, 22, 0, 0);
      expect(await failingService.checkNow(), isFalse);
      expect(shutdownCalls, 1);
      expect(failingService.lastError, contains('권한 없음'));
      expect(failingService.nextScheduledAt, DateTime(2026, 12, 2, 22, 0));
      expect(await failingService.checkNow(), isFalse);
      expect(shutdownCalls, 1);
    });

    test('fires automatically via timer and cancels cleanly on detach',
        () async {
      final triggered = Completer<String>();
      final now = DateTime.now();
      final nextMinute = DateTime(
        now.year,
        now.month,
        now.day,
        now.hour,
        now.minute,
      ).add(const Duration(minutes: 1));
      var simulatedNow = nextMinute.subtract(const Duration(milliseconds: 60));
      final hh = nextMinute.hour.toString().padLeft(2, '0');
      final mm = nextMinute.minute.toString().padLeft(2, '0');
      final stopwatch = Stopwatch()..start();

      final service = ScheduledShutdownService(
        clock: () => simulatedNow.add(stopwatch.elapsed),
        shutdownComputer: (message) async {
          if (!triggered.isCompleted) triggered.complete(message);
        },
        supportedOverride: true,
        checkInterval: const Duration(milliseconds: 50),
      );
      addTearDown(service.detach);

      service.attach(
        config: ScheduledShutdownConfig(enabled: true, time: '$hh:$mm'),
      );

      final message = await triggered.future.timeout(
        const Duration(seconds: 2),
      );
      expect(message, contains('$hh:$mm'));
      service.detach();
    });

    test('web admin API saves, validates, and reports scheduledShutdown status',
        () async {
      final root =
          await Directory.systemTemp.createTemp('admin-scheduled-shutdown-');
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close();

      final defaultsJson = jsonDecode(
        File('assets/config/menu.defaults.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      defaultsJson.remove('uiTheme');
      final overrideFile =
          File('${root.path}${Platform.pathSeparator}menu.override.json');
      final loader = MenuConfigLoader(
        overridePath: overrideFile.path,
        defaultsReader: () async => defaultsJson,
      );
      final pinStore = AdminPinStore(
        file: File('${root.path}${Platform.pathSeparator}admin-pin.json'),
        iterations: 1,
      );
      final settingsStore = AdminApiSettingsStore(
        file: File('${root.path}${Platform.pathSeparator}admin-api.json'),
      );
      await settingsStore.save(
        AdminApiSettings(
          port: port,
          mdnsEnabled: false,
          webAdminSshForwardingEnabled: false,
        ),
      );

      final fixedNow = DateTime(2026, 12, 1, 16, 30);
      final shutdownService = ScheduledShutdownService(
        clock: () => fixedNow,
        shutdownComputer: (_) async {},
        supportedOverride: true,
        autoTimer: false,
      );
      shutdownService.attach(config: ScheduledShutdownConfig.defaults);

      final controller = AdminApiController(
        pinStore: pinStore,
        settingsStore: settingsStore,
        exdataFileService:
            ExdataFileService(rootPath: '${root.path}${Platform.pathSeparator}exdata'),
        uiThemeService: UiThemeService(
          userThemeDirectory: '${root.path}${Platform.pathSeparator}themes',
          preloadedThemeLoader: () async => [],
        ),
        mdnsPublisher: _NoopMdnsPublisher(),
        pageLoader: () async => '<html>admin</html>',
        statusProvider: () async => {
          'running': true,
          'scheduledShutdown': shutdownService.status(),
        },
        actionHandler: (_) async => {},
        configReader: loader.readOverride,
        effectiveConfigReader: loader.readEffective,
        defaultConfigReader: loader.readDefaults,
        configWriter: (body) async {
          await loader.saveOverride(body);
          final parsed = MenuConfigLoader.parse(await loader.readEffective());
          shutdownService.configure(parsed.scheduledShutdown);
        },
      );

      final client = http.Client();
      try {
        await controller.initialize();
        final login = await client.post(
          Uri.parse('http://127.0.0.1:$port/api/login'),
          headers: {'content-type': 'application/json'},
          body: json.encode({'pin': AdminPinStore.defaultPin}),
        );
        final token = json.decode(login.body)['token'] as String;
        final headers = {
          'authorization': 'Bearer $token',
          'content-type': 'application/json',
        };

        // 잘못된 시각은 400으로 거부한다.
        final invalidSave = await client.put(
          Uri.parse('http://127.0.0.1:$port/api/config'),
          headers: headers,
          body: json.encode({
            'schemaVersion': 2,
            'scheduledShutdown': {'enabled': true, 'time': '25:00'},
          }),
        );
        expect(invalidSave.statusCode, 400);

        // 유효한 예약 종료 시각을 저장하면 즉시 스케줄러 상태에 반영된다.
        final validSave = await client.put(
          Uri.parse('http://127.0.0.1:$port/api/config'),
          headers: headers,
          body: json.encode({
            'schemaVersion': 2,
            'scheduledShutdown': {'enabled': true, 'time': '21:30'},
          }),
        );
        expect(validSave.statusCode, 200);

        final statusResponse = await client.get(
          Uri.parse('http://127.0.0.1:$port/api/status'),
          headers: headers,
        );
        expect(statusResponse.statusCode, 200);
        final statusJson = json.decode(statusResponse.body) as Map<String, dynamic>;
        final scheduled = statusJson['scheduledShutdown'] as Map<String, dynamic>;
        expect(scheduled['enabled'], isTrue);
        expect(scheduled['time'], '21:30');
        expect(scheduled['supported'], isTrue);
        expect(scheduled['nextShutdownLocal'], '2026-12-01 21:30');

        final effectiveResponse = await client.get(
          Uri.parse('http://127.0.0.1:$port/api/config/effective'),
          headers: headers,
        );
        expect(
          (json.decode(effectiveResponse.body) as Map)['scheduledShutdown'],
          {'enabled': true, 'time': '21:30'},
        );
      } finally {
        shutdownService.detach();
        client.close();
        await controller.close();
        controller.dispose();
        await root.delete(recursive: true);
      }
    });
  });
}
