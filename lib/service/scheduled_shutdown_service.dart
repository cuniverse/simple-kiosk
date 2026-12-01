import 'dart:async';
import 'dart:io';

import '../model/scheduled_shutdown_config.dart';
import 'app_logger.dart';
import 'windows_kiosk_mode.dart';

/// 매일 지정한 현지 시각에 Windows PC 자동 종료를 예약·실행한다.
///
/// 긴 단일 타이머 대신 짧은 주기로 시스템 현지 시각을 다시 확인해,
/// PC 절전 복귀나 NTP 시각 보정 이후에도 예정 시각 오차를 줄이고
/// 이미 크게 지난 과거 예약으로 오동작하지 않도록 방어한다.
class ScheduledShutdownService {
  ScheduledShutdownService({
    DateTime Function()? clock,
    Future<void> Function(String message)? shutdownComputer,
    Future<void> Function()? beforeShutdown,
    bool? supportedOverride,
    this.checkInterval = const Duration(seconds: 30),
    this.maxMissedDelay = const Duration(minutes: 5),
    bool autoTimer = true,
  })  : _now = clock ?? DateTime.now,
        _shutdownComputer = shutdownComputer ??
            ((message) => WindowsKioskMode.shutdownComputer(message: message)),
        _beforeShutdown = beforeShutdown,
        _supportedOverride = supportedOverride,
        _autoTimer = autoTimer;

  /// 설정 재적용으로 화면이 재생성되어도 당일 실행 이력과 예약 상태를 유지한다.
  static final ScheduledShutdownService instance = ScheduledShutdownService();

  /// 시스템 시계 변화를 감지하기 위한 최대 재확인 주기.
  final Duration checkInterval;

  /// 예약 시각이 지났더라도 자동 종료를 허용하는 최대 지연 시간.
  /// PC가 절전에서 몇 시간 뒤 깨어난 경우 즉시 꺼지지 않도록 막는다.
  final Duration maxMissedDelay;

  final DateTime Function() _now;
  final Future<void> Function(String message) _shutdownComputer;
  Future<void> Function()? _beforeShutdown;
  final bool? _supportedOverride;
  final bool _autoTimer;

  ScheduledShutdownConfig _config = ScheduledShutdownConfig.defaults;
  bool _configured = false;
  bool _attached = false;
  Timer? _timer;
  DateTime? _nextScheduledAt;
  DateTime? _lastTriggeredAt;
  String? _lastTriggeredOccurrenceKey;
  String? _lastError;
  bool _triggerInProgress = false;

  bool get supported => _supportedOverride ?? Platform.isWindows;
  ScheduledShutdownConfig get config => _config;
  DateTime? get nextScheduledAt =>
      supported && _config.enabled ? _nextScheduledAt : null;
  DateTime? get lastTriggeredAt => _lastTriggeredAt;
  String? get lastError => _lastError;

  /// 메인 화면이 마운트될 때 호출한다.
  void attach({
    required ScheduledShutdownConfig config,
    Future<void> Function()? beforeShutdown,
  }) {
    _attached = true;
    if (beforeShutdown != null) _beforeShutdown = beforeShutdown;
    configure(config);
  }

  /// 예약 자동 종료 설정을 반영한다.
  void configure(ScheduledShutdownConfig config) {
    final wasEnabled = _configured && _config.enabled;
    final changed = !_configured || config != _config;
    _config = config;
    _configured = true;

    if (!supported || !config.enabled) {
      _cancelTimer();
      _nextScheduledAt = null;
      if (changed) {
        _lastError = null;
        if (wasEnabled && supported) {
          AppLogger.info(LogCategory.app, '예약 자동 종료를 비활성화했습니다.');
        }
      }
      return;
    }

    final now = _now();
    if (changed || _nextScheduledAt == null) {
      _lastError = null;
      _nextScheduledAt = computeNextScheduledAt(
        config,
        now,
        excludeOccurrenceKey: _lastTriggeredOccurrenceKey,
      );
      AppLogger.info(
        LogCategory.app,
        '예약 자동 종료 설정: 매일 ${config.time} '
        '(다음 종료: ${formatLocalDateTime(_nextScheduledAt!)})',
      );
    }

    if (!_attached) {
      _cancelTimer();
      return;
    }

    if (!now.isBefore(_nextScheduledAt!)) {
      if (_autoTimer) {
        unawaited(checkNow());
      }
    } else {
      _scheduleNextCheck(now, _nextScheduledAt!);
    }
  }

  /// 메인 화면이 해제될 때 타이머만 중지한다. 상태는 다음 [attach]로 이어진다.
  void detach() {
    _attached = false;
    _cancelTimer();
  }

  /// 현재 시각 기준으로 예약 종료 시각 도달 여부를 확인하고 필요 시 PC 종료를 요청한다.
  ///
  /// 이번 호출에서 PC 종료 요청이 성공하면 `true`를 반환한다.
  Future<bool> checkNow() async {
    if (!_attached || !supported || !_config.enabled) {
      _cancelTimer();
      return false;
    }
    if (_triggerInProgress) return false;

    final now = _now();
    var target = _nextScheduledAt;
    if (target == null) {
      target = computeNextScheduledAt(
        _config,
        now,
        excludeOccurrenceKey: _lastTriggeredOccurrenceKey,
      );
      _nextScheduledAt = target;
      _scheduleNextCheck(now, target);
      return false;
    }

    // 시스템 시각이 뒤로 보정되어 오늘의 더 이른 미실행 예약 시각이 생긴 경우 재계산한다.
    final earliestFuture = computeNextScheduledAt(
      _config,
      now,
      excludeOccurrenceKey: _lastTriggeredOccurrenceKey,
    );
    if (earliestFuture.isBefore(target)) {
      _nextScheduledAt = earliestFuture;
      target = earliestFuture;
    }

    if (now.isBefore(target)) {
      _scheduleNextCheck(now, target);
      return false;
    }

    final delay = now.difference(target);
    if (delay > maxMissedDelay) {
      final next = computeNextScheduledAt(
        _config,
        now,
        excludeOccurrenceKey: _lastTriggeredOccurrenceKey,
      );
      AppLogger.info(
        LogCategory.app,
        '지나간 예약 자동 종료 시각(${formatLocalDateTime(target)})을 건너뛰고 '
        '다음 예약(${formatLocalDateTime(next)})으로 변경합니다.',
      );
      _nextScheduledAt = next;
      _scheduleNextCheck(now, next);
      return false;
    }

    final key = occurrenceKey(target);
    if (_lastTriggeredOccurrenceKey == key) {
      final next = computeNextScheduledAt(
        _config,
        now,
        excludeOccurrenceKey: key,
      );
      _nextScheduledAt = next;
      _scheduleNextCheck(now, next);
      return false;
    }

    _cancelTimer();
    _triggerInProgress = true;
    final configuredTime = _config.time;
    _lastTriggeredOccurrenceKey = key;
    _lastTriggeredAt = now;
    _lastError = null;
    _nextScheduledAt = computeNextScheduledAt(
      _config,
      now,
      excludeOccurrenceKey: key,
    );

    AppLogger.info(
      LogCategory.app,
      '예약 자동 종료 시각($configuredTime)이 되어 PC 종료를 요청합니다.',
    );

    try {
      try {
        await _beforeShutdown?.call();
      } catch (error, stackTrace) {
        AppLogger.error(LogCategory.app, error, stackTrace);
      }
      if (!_attached || !supported || !_config.enabled) {
        return false;
      }
      await _shutdownComputer(
        '예약 자동 종료 시각($configuredTime)이 되어 PC를 종료합니다.',
      );
      return true;
    } catch (error, stackTrace) {
      _lastError = '$error';
      AppLogger.error(LogCategory.app, error, stackTrace);
      return false;
    } finally {
      _triggerInProgress = false;
      if (_attached &&
          supported &&
          _config.enabled &&
          _nextScheduledAt != null) {
        _scheduleNextCheck(_now(), _nextScheduledAt!);
      }
    }
  }

  Map<String, dynamic> status() {
    final next = nextScheduledAt;
    return {
      'enabled': _config.enabled,
      'time': _config.time,
      'supported': supported,
      'nextShutdownAt': next?.toUtc().toIso8601String(),
      'nextShutdownLocal': next == null ? null : formatLocalDateTime(next),
      'lastTriggeredAt': _lastTriggeredAt?.toUtc().toIso8601String(),
      'lastError': _lastError,
    };
  }

  /// [now] 이후 가장 가까운 예약 종료 현지 시각을 계산한다.
  ///
  /// 현재 시각과 같거나 이미 지난 경우, 또는 이미 실행한 [excludeOccurrenceKey]와
  /// 같은 회차라면 다음 날 같은 시각을 반환한다.
  static DateTime computeNextScheduledAt(
    ScheduledShutdownConfig config,
    DateTime now, {
    String? excludeOccurrenceKey,
  }) {
    var candidate = DateTime(
      now.year,
      now.month,
      now.day,
      config.hour,
      config.minute,
    );
    if (!candidate.isAfter(now) ||
        occurrenceKey(candidate) == excludeOccurrenceKey) {
      candidate = DateTime(
        now.year,
        now.month,
        now.day + 1,
        config.hour,
        config.minute,
      );
    }
    return candidate;
  }

  static String occurrenceKey(DateTime time) => formatLocalDateTime(time);

  static String formatLocalDateTime(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }

  void _scheduleNextCheck(DateTime now, DateTime target) {
    _cancelTimer();
    if (!_autoTimer || !_attached || !supported || !_config.enabled) return;
    final remaining = target.difference(now);
    final Duration delay;
    if (remaining <= Duration.zero) {
      delay = Duration.zero;
    } else if (remaining <= checkInterval) {
      // OS 타이머 해상도로 1~2ms 일찍 깨어나는 경우를 줄이기 위해 약간의 여유를 둔다.
      delay = remaining + const Duration(milliseconds: 10);
    } else {
      delay = checkInterval;
    }
    _timer = Timer(delay, () => unawaited(checkNow()));
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
  }
}
