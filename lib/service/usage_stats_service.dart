import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'app_logger.dart';
import 'runtime_paths.dart';

/// 통계 조회 조건. 집계는 별도 isolate에서 하므로 전송 가능한 값만 담는다.
class UsageStatsQuery {
  const UsageStatsQuery({
    required this.directory,
    required this.from,
    required this.to,
    this.labels = const {},
  });

  final String directory;

  /// 조회 시작일·종료일(둘 다 포함, 기기 현지 날짜).
  final DateTime from;
  final DateTime to;

  /// [usageLanguageKey] 등으로 만든 키 → 화면에 표시할 이름.
  final Map<String, String> labels;
}

String usageLanguageKey(String languageId) => 'l\n$languageId';

String usageTopicKey(String languageId, String topicId) =>
    't\n$languageId\n$topicId';

String usageMenuKey(String languageId, String topicId, String menuId) =>
    'm\n$languageId\n$topicId\n$menuId';

/// 방문자의 사이니지 이용을 기록하고 집계한다.
///
/// "이용 1회"는 화면보호기가 풀린 순간(또는 대기 중이 아닐 때의 첫 터치)부터
/// 다시 화면보호기로 돌아갈 때까지다. 이용 시간은 첫 터치부터 **마지막 터치**까지로
/// 재므로 화면보호기 진입을 기다리는 무입력 시간은 포함하지 않는다.
///
/// 기록은 `stats/usage-YYYY-MM.jsonl`에 한 줄씩 추가한다.
/// - 이용: `{"k":"s","t":"2026-11-11T10:03:12","dur":45,"sel":[...],"x":"remote"}`
/// - 가동: `{"k":"u","t":"2026-11-11T10:10:00","sec":600}`
///
/// 터치 좌표나 입력 내용은 기록하지 않는다.
class UsageStatsService {
  UsageStatsService({
    String? directory,
    DateTime Function()? clock,
    bool autoTick = true,
  })  : _directoryOverride = directory,
        _now = clock ?? DateTime.now,
        _autoTick = autoTick;

  /// 설정을 다시 적용해 화면이 재생성되어도 진행 중인 이용과 가동 시간을 잇는다.
  static final UsageStatsService instance = UsageStatsService();

  /// 이번 달과 그 앞 36개월(3년)의 기록을 보관한다.
  static const int retentionMonths = 36;
  static const Duration tickInterval = Duration(seconds: 30);
  static const Duration heartbeatInterval = Duration(minutes: 10);

  /// 웹 관리자가 보낸 터치가 앱에 도착하기까지 기다리는 시간.
  static const Duration remoteInputWindow = Duration(seconds: 3);
  static const int defaultInactivitySeconds = 180;

  /// 아무것도 고르지 않고 이 시간 안에 끝난 이용은 "바로 떠남"으로 센다.
  static const int bounceSeconds = 10;
  static const int _maxSelectionsPerSession = 200;

  final String? _directoryOverride;
  final DateTime Function() _now;
  final bool _autoTick;

  Timer? _timer;
  bool _idle = false;
  bool _adminActive = false;
  Duration? _inactivityTimeout =
      const Duration(seconds: defaultInactivitySeconds);
  _OpenSession? _session;
  DateTime? _remoteUntil;
  DateTime? _lastTick;
  Duration _pendingUptime = Duration.zero;
  String? _lastPurgeDay;
  bool _writeFailureLogged = false;
  Future<void> _writeQueue = Future<void>.value();

  String? get _directory => _directoryOverride ?? RuntimePaths.stats;

  /// 기록할 위치가 없는 플랫폼에서는 통계를 쓰지 않는다.
  bool get available => _directory != null;

  /// 화면이 만들어질 때 호출한다. [idle]은 화면보호기로 시작하는지 여부.
  void attach({required bool idle}) {
    if (!available) return;
    _lastTick ??= _now();
    if (_autoTick) {
      _timer ??= Timer.periodic(tickInterval, (_) => tick());
    }
    _idle = idle;
    if (idle) _closeSession();
    _purgeIfNeeded(_now());
  }

  /// 화면이 사라질 때 주기 작업만 멈춘다. 진행 중인 이용은 다음 [attach]로 이어진다.
  void detach() {
    _timer?.cancel();
    _timer = null;
  }

  /// 화면보호기가 무입력으로 자동 진입하면([idleGateEndsSessions]) 그 진입이 이용의
  /// 끝이다. 그렇지 않으면 [idleTimeoutSec](없으면 3분) 동안 입력이 없을 때 끝낸다.
  void configure({
    required bool idleGateEndsSessions,
    required int idleTimeoutSec,
  }) {
    _inactivityTimeout = idleGateEndsSessions
        ? null
        : Duration(
            seconds:
                idleTimeoutSec > 0 ? idleTimeoutSec : defaultInactivitySeconds,
          );
  }

  /// 화면보호기가 풀렸다.
  void onWake() {
    _idle = false;
    _touch();
  }

  /// 화면보호기로 돌아갔다.
  void onEnterIdle() {
    _idle = true;
    _closeSession();
  }

  /// 화면을 누르거나 끌거나 휠을 굴렸다.
  void onPointerActivity() {
    if (_idle) return;
    _touch();
  }

  void recordTopicSelection(String languageId, String topicId) =>
      _recordSelection(languageId, topicId, null);

  void recordMenuSelection(String languageId, String topicId, String menuId) =>
      _recordSelection(languageId, topicId, menuId);

  /// 웹 관리자 미리보기에서 터치를 보내기 직전에 호출한다. 이어서 도착하는 입력이
  /// 들어간 이용은 방문자 통계에서 제외한다.
  void noteRemoteInput() {
    if (!available) return;
    _remoteUntil = _now().add(remoteInputWindow);
  }

  /// 관리자 설정 화면이 열려 있는 동안의 이용은 방문자 통계에서 제외한다.
  void setAdminActive(bool active) {
    _adminActive = active;
    if (active) _session?.excluded ??= 'admin';
  }

  /// 주기 작업: 가동 시간 누적, 무입력 이용 종료, 보관 기간이 지난 기록 삭제.
  void tick() {
    if (!available) return;
    final now = _now();
    final elapsed = now.difference(_lastTick ?? now);
    _lastTick = now;
    if (!elapsed.isNegative) {
      // PC 절전에서 깨어난 직후처럼 간격이 크게 벌어지면 가동으로 세지 않는다.
      _pendingUptime += elapsed > tickInterval * 2 ? tickInterval : elapsed;
    }
    if (_pendingUptime >= heartbeatInterval) _writeUptime(now);
    final session = _session;
    final timeout = _inactivityTimeout;
    if (session != null &&
        timeout != null &&
        now.difference(session.lastActivity) >= timeout) {
      _closeSession();
    }
    _purgeIfNeeded(now);
  }

  /// 진행 중인 이용과 누적된 가동 시간을 파일에 남긴다(종료·재시작 직전).
  Future<void> flush() async {
    if (!available) return;
    _closeSession();
    if (_pendingUptime.inSeconds > 0) _writeUptime(_now());
    try {
      await _writeQueue.timeout(const Duration(seconds: 2));
    } catch (_) {
      // 종료를 막지 않는다.
    }
  }

  Future<void> dispose() async {
    _timer?.cancel();
    _timer = null;
    await flush();
  }

  /// [from]~[to](현지 날짜, 둘 다 포함) 기간의 통계.
  Future<Map<String, dynamic>> query({
    required DateTime from,
    required DateTime to,
    Map<String, String> labels = const {},
  }) async {
    final directory = _directory;
    if (directory == null) return {'available': false};
    await _writeQueue;
    final result = await _runInIsolate(
      aggregateUsageStats,
      UsageStatsQuery(directory: directory, from: from, to: to, labels: labels),
    );
    return {'available': true, 'retentionMonths': retentionMonths, ...result};
  }

  /// 같은 기간의 이용 기록을 한 줄에 1회씩 담은 CSV.
  Future<String> exportCsv({
    required DateTime from,
    required DateTime to,
    Map<String, String> labels = const {},
  }) async {
    final directory = _directory;
    if (directory == null) return '';
    await _writeQueue;
    return _runInIsolate(
      exportUsageStatsCsv,
      UsageStatsQuery(directory: directory, from: from, to: to, labels: labels),
    );
  }

  // 인스턴스 상태(타이머 등)가 isolate로 넘어가지 않도록 static으로 둔다.
  static Future<T> _runInIsolate<T>(
    T Function(UsageStatsQuery) job,
    UsageStatsQuery query,
  ) =>
      Isolate.run(() => job(query));

  void _touch() {
    if (!available) return;
    final now = _now();
    final session = _session ??= _OpenSession(now);
    session.lastActivity = now;
    if (_adminActive) {
      session.excluded ??= 'admin';
    } else if (_remoteUntil != null && !now.isAfter(_remoteUntil!)) {
      session.excluded ??= 'remote';
    }
  }

  void _recordSelection(String languageId, String topicId, String? menuId) {
    if (!available || _idle) return;
    _touch();
    final session = _session!;
    if (session.selections.length >= _maxSelectionsPerSession) return;
    session.selections.add({
      'at': session.lastActivity.difference(session.start).inSeconds,
      'l': languageId,
      'p': topicId,
      if (menuId != null) 'm': menuId,
    });
  }

  void _closeSession() {
    final session = _session;
    if (session == null) return;
    _session = null;
    final duration = session.lastActivity.difference(session.start).inSeconds;
    _append(session.start, {
      'k': 's',
      't': _stamp(session.start),
      'dur': duration < 0 ? 0 : duration,
      if (session.selections.isNotEmpty) 'sel': session.selections,
      if (session.excluded != null) 'x': session.excluded,
    });
  }

  void _writeUptime(DateTime now) {
    final seconds = _pendingUptime.inSeconds;
    _pendingUptime = Duration.zero;
    if (seconds <= 0) return;
    _append(now, {'k': 'u', 't': _stamp(now), 'sec': seconds});
  }

  void _append(DateTime at, Map<String, Object?> record) {
    final directory = _directory;
    if (directory == null) return;
    final path = '$directory${Platform.pathSeparator}'
        '${usageStatsFileName(at.year, at.month)}';
    final line = '${json.encode(record)}\n';
    _writeQueue = _writeQueue.then((_) async {
      try {
        final file = File(path);
        await file.parent.create(recursive: true);
        await file.writeAsString(line, mode: FileMode.append, flush: true);
      } catch (error) {
        if (_writeFailureLogged) return;
        _writeFailureLogged = true;
        AppLogger.warning(
          LogCategory.app,
          'Usage statistics could not be written: $error',
        );
      }
    });
  }

  void _purgeIfNeeded(DateTime now) {
    final day = _dateKey(now);
    if (_lastPurgeDay == day) return;
    _lastPurgeDay = day;
    final directory = _directory;
    if (directory == null) return;
    final oldest = DateTime(now.year, now.month - retentionMonths);
    final oldestName = usageStatsFileName(oldest.year, oldest.month);
    _writeQueue = _writeQueue.then((_) async {
      try {
        final folder = Directory(directory);
        if (!await folder.exists()) return;
        await for (final entity in folder.list()) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.last;
          if (!_usageFilePattern.hasMatch(name)) continue;
          if (name.compareTo(oldestName) < 0) await entity.delete();
        }
      } catch (error) {
        AppLogger.warning(
          LogCategory.app,
          'Old usage statistics could not be removed: $error',
        );
      }
    });
  }
}

class _OpenSession {
  _OpenSession(this.start) : lastActivity = start;

  final DateTime start;
  DateTime lastActivity;
  final List<Map<String, Object>> selections = [];
  String? excluded;
}

final RegExp _usageFilePattern = RegExp(r'^usage-\d{4}-\d{2}\.jsonl$');

String usageStatsFileName(int year, int month) =>
    'usage-${year.toString().padLeft(4, '0')}-'
    '${month.toString().padLeft(2, '0')}.jsonl';

String _two(int value) => value.toString().padLeft(2, '0');

String _dateKey(DateTime time) =>
    '${time.year.toString().padLeft(4, '0')}-${_two(time.month)}-${_two(time.day)}';

/// 현지 시각을 초 단위까지 적는다. 요일·시간대 집계를 현지 기준으로 하기 위함이다.
String _stamp(DateTime time) =>
    '${_dateKey(time)}T${_two(time.hour)}:${_two(time.minute)}:${_two(time.second)}';

/// 조회 기간에 걸친 월별 파일을 읽어 기간 안의 기록마다 [visit]를 호출한다.
void _forEachRecord(
  UsageStatsQuery query,
  void Function(Map<String, dynamic> record, String stamp) visit,
) {
  final fromKey = _dateKey(query.from);
  final toKey = _dateKey(query.to);
  for (var month = DateTime(query.from.year, query.from.month);
      !month.isAfter(DateTime(query.to.year, query.to.month));
      month = DateTime(month.year, month.month + 1)) {
    final file = File(
      '${query.directory}${Platform.pathSeparator}'
      '${usageStatsFileName(month.year, month.month)}',
    );
    if (!file.existsSync()) continue;
    final List<String> lines;
    try {
      lines = file.readAsLinesSync();
    } catch (_) {
      continue;
    }
    for (final line in lines) {
      if (line.isEmpty) continue;
      try {
        final record = json.decode(line);
        if (record is! Map<String, dynamic>) continue;
        final stamp = record['t'];
        if (stamp is! String || stamp.length < 19) continue;
        final date = stamp.substring(0, 10);
        if (date.compareTo(fromKey) < 0 || date.compareTo(toKey) > 0) continue;
        visit(record, stamp);
      } catch (_) {
        // 전원 차단 등으로 잘린 줄은 건너뛴다.
      }
    }
  }
}

int _nonNegativeInt(Object? value) {
  if (value is! num || !value.isFinite) return 0;
  final result = value.toInt();
  return result < 0 ? 0 : result;
}

class _DayTotals {
  int sessions = 0;
  int durationSeconds = 0;
  int uptimeSeconds = 0;
}

/// 기간 통계를 계산한다. 파일을 동기적으로 읽으므로 isolate에서 실행한다.
Map<String, dynamic> aggregateUsageStats(UsageStatsQuery query) {
  final days = <String, _DayTotals>{};
  for (var day = DateTime(query.from.year, query.from.month, query.from.day);
      !day.isAfter(query.to);
      day = DateTime(day.year, day.month, day.day + 1)) {
    days[_dateKey(day)] = _DayTotals();
  }
  // 요일(월=0 … 일=6) × 시(0~23)별 이용 횟수.
  final heatmap = List.generate(7, (_) => List<int>.filled(24, 0));
  final languages = <String, int>{};
  final topics = <String, int>{};
  final topicIds = <String, List<String>>{};
  final menus = <String, int>{};
  final menuIds = <String, List<String>>{};
  var sessions = 0;
  var bounceSessions = 0;
  var engagedDuration = 0;
  var durationSeconds = 0;
  var menuSelections = 0;
  var topicSelections = 0;
  var uptimeSeconds = 0;
  var excludedSessions = 0;

  _forEachRecord(query, (record, stamp) {
    final day = days[stamp.substring(0, 10)];
    if (day == null) return;
    if (record['k'] == 'u') {
      final seconds = _nonNegativeInt(record['sec']);
      day.uptimeSeconds += seconds;
      uptimeSeconds += seconds;
      return;
    }
    if (record['k'] != 's') return;
    if (record['x'] != null) {
      excludedSessions += 1;
      return;
    }
    final duration = _nonNegativeInt(record['dur']);
    final rawSelections = record['sel'];
    final selections = rawSelections is List ? rawSelections : const [];
    sessions += 1;
    durationSeconds += duration;
    day.sessions += 1;
    day.durationSeconds += duration;
    final hour = int.tryParse(stamp.substring(11, 13)) ?? 0;
    final weekday = DateTime(
      int.parse(stamp.substring(0, 4)),
      int.parse(stamp.substring(5, 7)),
      int.parse(stamp.substring(8, 10)),
    ).weekday;
    heatmap[weekday - 1][hour.clamp(0, 23)] += 1;
    if (selections.isEmpty && duration < UsageStatsService.bounceSeconds) {
      bounceSessions += 1;
    } else {
      engagedDuration += duration;
    }
    final sessionLanguages = <String>{};
    for (final selection in selections) {
      if (selection is! Map) continue;
      final language = selection['l'];
      final topic = selection['p'];
      final menu = selection['m'];
      if (language is! String || topic is! String) continue;
      sessionLanguages.add(language);
      if (menu is String) {
        final key = usageMenuKey(language, topic, menu);
        menus[key] = (menus[key] ?? 0) + 1;
        menuIds[key] = [language, topic, menu];
        menuSelections += 1;
      } else {
        final key = usageTopicKey(language, topic);
        topics[key] = (topics[key] ?? 0) + 1;
        topicIds[key] = [language, topic];
        topicSelections += 1;
      }
    }
    for (final language in sessionLanguages) {
      languages[language] = (languages[language] ?? 0) + 1;
    }
  });

  final labels = query.labels;
  String languageLabel(String id) => labels[usageLanguageKey(id)] ?? id;
  String topicLabel(String language, String id) =>
      labels[usageTopicKey(language, id)] ?? id;
  List<MapEntry<String, int>> ranked(Map<String, int> counts) =>
      counts.entries.toList()
        ..sort((a, b) {
          final byCount = b.value.compareTo(a.value);
          return byCount != 0 ? byCount : a.key.compareTo(b.key);
        });

  return {
    'from': _dateKey(query.from),
    'to': _dateKey(query.to),
    'bounceSeconds': UsageStatsService.bounceSeconds,
    'totals': {
      'sessions': sessions,
      'bounceSessions': bounceSessions,
      'engagedSessions': sessions - bounceSessions,
      'durationSeconds': durationSeconds,
      'engagedDurationSeconds': engagedDuration,
      'menuSelections': menuSelections,
      'topicSelections': topicSelections,
      'uptimeSeconds': uptimeSeconds,
      'excludedSessions': excludedSessions,
      'activeDays': days.values.where((day) => day.sessions > 0).length,
    },
    'daily': [
      for (final entry in days.entries)
        {
          'date': entry.key,
          'sessions': entry.value.sessions,
          'durationSeconds': entry.value.durationSeconds,
          'uptimeSeconds': entry.value.uptimeSeconds,
        },
    ],
    'heatmap': heatmap,
    'languages': [
      for (final entry in ranked(languages))
        {
          'language': entry.key,
          'label': languageLabel(entry.key),
          'sessions': entry.value,
        },
    ],
    'topics': [
      for (final entry in ranked(topics))
        {
          'language': topicIds[entry.key]![0],
          'topic': topicIds[entry.key]![1],
          'languageLabel': languageLabel(topicIds[entry.key]![0]),
          'label': topicLabel(topicIds[entry.key]![0], topicIds[entry.key]![1]),
          'current': labels.containsKey(entry.key),
          'count': entry.value,
        },
    ],
    'menus': [
      for (final entry in ranked(menus))
        {
          'language': menuIds[entry.key]![0],
          'topic': menuIds[entry.key]![1],
          'menu': menuIds[entry.key]![2],
          'languageLabel': languageLabel(menuIds[entry.key]![0]),
          'topicLabel':
              topicLabel(menuIds[entry.key]![0], menuIds[entry.key]![1]),
          'label': labels[entry.key] ?? menuIds[entry.key]![2],
          'current': labels.containsKey(entry.key),
          'count': entry.value,
        },
    ],
  };
}

String _csvField(Object? value) {
  final text = '${value ?? ''}';
  return text.contains(RegExp('[",\r\n]'))
      ? '"${text.replaceAll('"', '""')}"'
      : text;
}

/// 이용 기록을 한 줄에 1회씩 담은 CSV. Excel이 한글을 읽도록 BOM을 붙인다.
String exportUsageStatsCsv(UsageStatsQuery query) {
  final labels = query.labels;
  final rows = <List<Object?>>[];
  _forEachRecord(query, (record, stamp) {
    if (record['k'] != 's') return;
    final rawSelections = record['sel'];
    final selections = rawSelections is List ? rawSelections : const [];
    String? firstLanguage;
    String? firstTopic;
    var menuCount = 0;
    final path = <String>[];
    for (final selection in selections) {
      if (selection is! Map) continue;
      final language = selection['l'];
      final topic = selection['p'];
      final menu = selection['m'];
      if (language is! String || topic is! String) continue;
      final topicName = labels[usageTopicKey(language, topic)] ?? topic;
      firstLanguage ??= labels[usageLanguageKey(language)] ?? language;
      firstTopic ??= topicName;
      if (menu is String) {
        menuCount += 1;
        path.add(labels[usageMenuKey(language, topic, menu)] ?? menu);
      } else {
        path.add('[$topicName]');
      }
    }
    final excluded = record['x'];
    rows.add([
      stamp.replaceFirst('T', ' '),
      _nonNegativeInt(record['dur']),
      firstLanguage,
      firstTopic,
      menuCount,
      path.join(' > '),
      switch (excluded) {
        null => '',
        'remote' => '원격 조작',
        'admin' => '관리자 설정',
        _ => '$excluded',
      },
    ]);
  });
  rows.sort((a, b) => '${a[0]}'.compareTo('${b[0]}'));
  final buffer = StringBuffer('﻿')
    ..writeln('시작 시각,이용 시간(초),언어,주제,메뉴 선택 수,선택 순서,통계 제외 사유');
  for (final row in rows) {
    buffer.writeln(row.map(_csvField).join(','));
  }
  return buffer.toString();
}
