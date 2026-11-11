import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:simple_kiosk/model/admin_api_settings.dart';
import 'package:simple_kiosk/service/admin_api_controller.dart';
import 'package:simple_kiosk/service/admin_api_settings_store.dart';
import 'package:simple_kiosk/service/admin_pin_store.dart';
import 'package:simple_kiosk/service/exdata_file_service.dart';
import 'package:simple_kiosk/service/mdns_service_controller.dart';
import 'package:simple_kiosk/service/screen_preview_service.dart';
import 'package:simple_kiosk/service/ui_theme_service.dart';
import 'package:simple_kiosk/service/usage_stats_service.dart';

class _Clock {
  _Clock(this.now);

  DateTime now;

  DateTime call() => now;

  void advance(Duration duration) => now = now.add(duration);
}

class _NoMdns implements MdnsPublisher {
  @override
  bool running = false;

  @override
  Future<void> start({required String hostname, required int port}) async {}

  @override
  Future<void> stop() async {}
}

Future<List<Map<String, dynamic>>> _records(Directory directory) async {
  final records = <Map<String, dynamic>>[];
  final files = directory.listSync().whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    for (final line in await file.readAsLines()) {
      if (line.isEmpty) continue;
      records.add(json.decode(line) as Map<String, dynamic>);
    }
  }
  return records;
}

void main() {
  late Directory directory;
  late _Clock clock;
  late UsageStatsService service;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('usage-stats-test-');
    // 2026-11-11은 수요일.
    clock = _Clock(DateTime(2026, 11, 11, 10, 0, 0));
    service = UsageStatsService(
      directory: directory.path,
      clock: clock.call,
      autoTick: false,
    );
  });

  tearDown(() async {
    await service.dispose();
    await directory.delete(recursive: true);
  });

  test('이용 1회는 깨운 시각부터 마지막 터치까지로 기록한다', () async {
    service
      ..configure(idleGateEndsSessions: true, idleTimeoutSec: 60)
      ..attach(idle: true);

    // 화면보호기 위의 터치(항목 넘기기 등)는 이용이 아니다.
    service.onPointerActivity();
    service.onWake();
    clock.advance(const Duration(seconds: 4));
    service.recordTopicSelection('ko', 'parish');
    clock.advance(const Duration(seconds: 6));
    service.recordMenuSelection('ko', 'parish', 'mass');
    clock.advance(const Duration(seconds: 20));
    service.onPointerActivity();
    // 무입력 60초 뒤 화면보호기 진입: 기다린 시간은 이용 시간에 넣지 않는다.
    clock.advance(const Duration(seconds: 60));
    service.onEnterIdle();
    await service.flush();

    final sessions =
        (await _records(directory)).where((r) => r['k'] == 's').toList();
    expect(sessions, hasLength(1));
    expect(sessions.single['t'], '2026-11-11T10:00:00');
    expect(sessions.single['dur'], 30);
    expect(sessions.single['sel'], [
      {'at': 4, 'l': 'ko', 'p': 'parish'},
      {'at': 10, 'l': 'ko', 'p': 'parish', 'm': 'mass'},
    ]);
    expect(sessions.single.containsKey('x'), isFalse);
  });

  test('원격 조작과 관리자 설정 중의 이용은 통계에서 제외한다', () async {
    service
      ..configure(idleGateEndsSessions: true, idleTimeoutSec: 60)
      ..attach(idle: true);

    service.noteRemoteInput();
    clock.advance(const Duration(seconds: 1));
    service.onWake();
    service.recordMenuSelection('ko', 'parish', 'mass');
    service.onEnterIdle();

    clock.advance(const Duration(minutes: 5));
    service.onWake();
    service.setAdminActive(true);
    service.onPointerActivity();
    service.setAdminActive(false);
    service.onEnterIdle();

    // 원격 입력 후 충분히 지난 뒤의 이용은 방문자 이용이다.
    clock.advance(const Duration(minutes: 5));
    service.onWake();
    service.recordMenuSelection('ko', 'parish', 'news');
    service.onEnterIdle();

    final result = await service.query(
      from: DateTime(2026, 11, 11),
      to: DateTime(2026, 11, 11),
    );
    final totals = result['totals'] as Map<String, dynamic>;
    expect(totals['sessions'], 1);
    expect(totals['excludedSessions'], 2);
    expect(totals['menuSelections'], 1);
    expect((result['menus'] as List).single['menu'], 'news');

    final excluded = (await _records(directory)).map((r) => r['x']).toList();
    expect(excluded, ['remote', 'admin', null]);
  });

  test('화면보호기가 이용을 끝내지 않으면 무입력 시간으로 끝낸다', () async {
    service
      ..configure(idleGateEndsSessions: false, idleTimeoutSec: 0)
      ..attach(idle: false);

    service.onPointerActivity();
    clock.advance(const Duration(seconds: 12));
    service.onPointerActivity();
    for (var i = 0; i < 5; i++) {
      clock.advance(UsageStatsService.tickInterval);
      service.tick();
    }
    expect(await _records(directory), isEmpty);

    clock.advance(UsageStatsService.tickInterval);
    service.tick();
    await service.flush();
    final sessions =
        (await _records(directory)).where((r) => r['k'] == 's').toList();
    expect(sessions, hasLength(1));
    expect(sessions.single['dur'], 12);

    // 끝난 뒤의 터치는 새 이용이다.
    service.onPointerActivity();
    await service.flush();
    expect(
      (await _records(directory)).where((r) => r['k'] == 's'),
      hasLength(2),
    );
  });

  test('가동 시간은 10분마다 기록하고 절전으로 벌어진 간격은 세지 않는다', () async {
    service.attach(idle: true);
    for (var i = 0; i < 20; i++) {
      clock.advance(UsageStatsService.tickInterval);
      service.tick();
    }
    // PC가 8시간 절전했다가 깨어났다.
    clock.advance(const Duration(hours: 8));
    service.tick();
    await service.flush();

    final uptime =
        (await _records(directory)).where((r) => r['k'] == 'u').toList();
    expect(uptime.map((r) => r['sec']), [600, 30]);
    expect(uptime.first['t'], '2026-11-11T10:10:00');
  });

  test('3년이 지난 달의 기록 파일만 삭제한다', () async {
    File named(int year, int month) => File(
          '${directory.path}${Platform.pathSeparator}'
          '${usageStatsFileName(year, month)}',
        );
    for (final file in [named(2023, 10), named(2023, 11), named(2026, 11)]) {
      await file.writeAsString('');
    }
    final unrelated =
        File('${directory.path}${Platform.pathSeparator}notes.txt');
    await unrelated.writeAsString('keep');

    service.attach(idle: true);
    await service.flush();

    expect(await named(2023, 10).exists(), isFalse);
    expect(await named(2023, 11).exists(), isTrue);
    expect(await named(2026, 11).exists(), isTrue);
    expect(await unrelated.exists(), isTrue);
  });

  test('기간 통계를 요일·시간대·메뉴·언어별로 집계한다', () async {
    final november = File(
      '${directory.path}${Platform.pathSeparator}'
      '${usageStatsFileName(2026, 11)}',
    );
    await november.writeAsString([
      // 수요일 10시: 메뉴 2회 선택.
      json.encode({
        'k': 's',
        't': '2026-11-11T10:03:12',
        'dur': 40,
        'sel': [
          {'at': 2, 'l': 'ko', 'p': 'parish'},
          {'at': 8, 'l': 'ko', 'p': 'parish', 'm': 'mass'},
          {'at': 20, 'l': 'ko', 'p': 'parish', 'm': 'news'},
        ],
      }),
      // 수요일 10시: 깨우기만 하고 떠남.
      json.encode({'k': 's', 't': '2026-11-11T10:30:00', 'dur': 0}),
      // 일요일 11시: 영어, 삭제된 메뉴.
      json.encode({
        'k': 's',
        't': '2026-11-15T11:00:00',
        'dur': 20,
        'sel': [
          {'at': 1, 'l': 'en', 'p': 'parish'},
          {'at': 5, 'l': 'en', 'p': 'parish', 'm': 'gone'},
          {'at': 9, 'l': 'en', 'p': 'parish', 'm': 'mass'},
        ],
      }),
      // 선택 없이 화면만 오래 본 이용은 "바로 떠남"이 아니다.
      json.encode({'k': 's', 't': '2026-11-15T12:00:00', 'dur': 15}),
      json.encode({
        'k': 's',
        't': '2026-11-15T13:00:00',
        'dur': 99,
        'x': 'remote',
      }),
      json.encode({'k': 'u', 't': '2026-11-11T10:10:00', 'sec': 600}),
      json.encode({'k': 'u', 't': '2026-11-15T11:10:00', 'sec': 400}),
      // 기간 밖.
      json.encode({'k': 's', 't': '2026-11-16T09:00:00', 'dur': 500}),
      '{"k":"s","t":"2026-11-12T09:00',
    ].join('\n'));

    final result = await service.query(
      from: DateTime(2026, 11, 10),
      to: DateTime(2026, 11, 15),
      labels: {
        usageLanguageKey('ko'): '한국어',
        usageTopicKey('ko', 'parish'): '본당 안내',
        usageMenuKey('ko', 'parish', 'mass'): '미사 시간',
        usageMenuKey('ko', 'parish', 'news'): '소식',
        usageLanguageKey('en'): 'English',
        usageTopicKey('en', 'parish'): 'Parish',
        usageMenuKey('en', 'parish', 'mass'): 'Mass times',
      },
    );

    expect(result['available'], isTrue);
    expect(result['retentionMonths'], 36);
    expect(result['totals'], {
      'sessions': 4,
      'bounceSessions': 1,
      'engagedSessions': 3,
      'durationSeconds': 75,
      'engagedDurationSeconds': 75,
      'menuSelections': 4,
      'topicSelections': 2,
      'uptimeSeconds': 1000,
      'excludedSessions': 1,
      'activeDays': 2,
    });
    final daily = result['daily'] as List;
    expect(daily, hasLength(6));
    expect(daily.first, {
      'date': '2026-11-10',
      'sessions': 0,
      'durationSeconds': 0,
      'uptimeSeconds': 0,
    });
    expect(daily[1], {
      'date': '2026-11-11',
      'sessions': 2,
      'durationSeconds': 40,
      'uptimeSeconds': 600,
    });
    final heatmap = result['heatmap'] as List;
    expect(heatmap[2][10], 2); // 수요일 10시
    expect(heatmap[6][11], 1); // 일요일 11시
    expect(heatmap[6][12], 1);
    expect(result['languages'], [
      {'language': 'en', 'label': 'English', 'sessions': 1},
      {'language': 'ko', 'label': '한국어', 'sessions': 1},
    ]);
    final menus = result['menus'] as List;
    expect(menus, hasLength(4));
    expect(
      menus.firstWhere((m) => m['menu'] == 'mass' && m['language'] == 'ko'),
      {
        'language': 'ko',
        'topic': 'parish',
        'menu': 'mass',
        'languageLabel': '한국어',
        'topicLabel': '본당 안내',
        'label': '미사 시간',
        'current': true,
        'count': 1,
      },
    );
    final removed = menus.firstWhere((m) => m['menu'] == 'gone');
    expect(removed['label'], 'gone');
    expect(removed['current'], isFalse);
    expect((result['topics'] as List).first['count'], 1);

    final csv = await service.exportCsv(
      from: DateTime(2026, 11, 10),
      to: DateTime(2026, 11, 15),
      labels: {
        usageLanguageKey('ko'): '한국어',
        usageTopicKey('ko', 'parish'): '본당 안내',
        usageMenuKey('ko', 'parish', 'mass'): '미사, 시간',
      },
    );
    final lines = const LineSplitter().convert(csv);
    expect(lines.first, '﻿시작 시각,이용 시간(초),언어,주제,메뉴 선택 수,선택 순서,통계 제외 사유');
    expect(lines, hasLength(6));
    expect(
      lines[1],
      '2026-11-11 10:03:12,40,한국어,본당 안내,2,"[본당 안내] > 미사, 시간 > news",',
    );
    expect(lines.last, '2026-11-15 13:00:00,99,,,0,,원격 조작');
  });

  test('관리 API는 사용 통계와 CSV를 인증 뒤에만 제공한다', () async {
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close();
    final separator = Platform.pathSeparator;
    final settingsStore = AdminApiSettingsStore(
      file: File('${directory.path}${separator}admin-api.json'),
    );
    await settingsStore.save(AdminApiSettings(
      port: port,
      mdnsEnabled: false,
      webAdminSshForwardingEnabled: false,
    ));
    final ranges = <String>[];
    var remoteInputs = 0;
    String day(DateTime date) => date.toIso8601String().substring(0, 10);
    final controller = AdminApiController(
      pinStore: AdminPinStore(
        file: File('${directory.path}${separator}admin-pin.json'),
        iterations: 1,
      ),
      settingsStore: settingsStore,
      exdataFileService:
          ExdataFileService(rootPath: '${directory.path}${separator}exdata'),
      uiThemeService: UiThemeService(
        userThemeDirectory: '${directory.path}${separator}themes',
        preloadedThemeLoader: () async => [],
      ),
      mdnsPublisher: _NoMdns(),
      screenPreviewService: ScreenPreviewService(
        wheelSender: (_, x, y, dx, dy) {},
      ),
      pageLoader: () async => '<html>admin</html>',
      statusProvider: () async => {},
      actionHandler: (_) async => {},
      configReader: () async => {},
      configWriter: (_) async {},
      usageStatsProvider: (from, to) async {
        ranges.add('${day(from)}~${day(to)}');
        return {'available': true};
      },
      usageStatsExporter: (from, to) async => '시작 시각\n',
      onRemoteInput: () => remoteInputs++,
    );
    final client = http.Client();
    try {
      await controller.initialize();
      final base = 'http://127.0.0.1:$port/api/usage-stats';
      final headers = {'x-admin-pin': AdminPinStore.defaultPin};

      expect((await client.get(Uri.parse(base))).statusCode, 401);

      final ok = await client.get(
        Uri.parse('$base?from=2026-10-01&to=2026-11-11'),
        headers: headers,
      );
      expect(ok.statusCode, 200);
      expect(json.decode(ok.body), {'available': true});
      expect(ranges, ['2026-10-01~2026-11-11']);

      for (final query in [
        'from=2026-11-12&to=2026-11-11',
        'from=2026-02-30&to=2026-03-01',
        'from=20261101&to=2026-11-11',
        'from=2020-01-01&to=2026-11-11',
      ]) {
        final rejected =
            await client.get(Uri.parse('$base?$query'), headers: headers);
        expect(rejected.statusCode, 400, reason: query);
      }
      expect(ranges, hasLength(1));

      final csv = await client.get(
        Uri.parse('$base/export?from=2026-10-01&to=2026-11-11'),
        headers: headers,
      );
      expect(csv.statusCode, 200);
      expect(csv.headers['content-type'], contains('text/csv'));
      expect(csv.headers['content-disposition'], contains('.csv'));
      expect(utf8.decode(csv.bodyBytes), '시작 시각\n');

      // 미리보기로 보낸 입력은 실제 화면에 닿기 전에 원격 조작으로 알린다.
      await client.post(
        Uri.parse('http://127.0.0.1:$port/api/screen-preview/wheel'),
        headers: {...headers, 'content-type': 'application/json'},
        body: json.encode({
          'frameId': 'unknown',
          'x': 0.5,
          'y': 0.5,
          'deltaX': 0,
          'deltaY': 120,
        }),
      );
      expect(remoteInputs, 1);
    } finally {
      client.close();
      await controller.close();
      controller.dispose();
    }
  });
}
