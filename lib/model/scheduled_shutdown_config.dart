/// 매일 지정한 시각에 PC를 자동 종료하는 설정.
class ScheduledShutdownConfig {
  static const String defaultTime = '22:00';
  static final RegExp _timePattern = RegExp(r'^([01]\d|2[0-3]):([0-5]\d)$');

  /// 예약 자동 종료 사용 여부.
  final bool enabled;

  /// 매일 PC를 종료할 현지 시각 (`HH:mm`, 24시간제 `00:00`~`23:59`).
  final String time;

  const ScheduledShutdownConfig({
    this.enabled = false,
    this.time = defaultTime,
  });

  static const ScheduledShutdownConfig defaults = ScheduledShutdownConfig();

  int get hour => int.parse(time.substring(0, 2));

  int get minute => int.parse(time.substring(3, 5));

  static bool isValidTime(String value) => _timePattern.hasMatch(value.trim());

  factory ScheduledShutdownConfig.fromJson(Object? raw) {
    if (raw == null) return defaults;
    if (raw is! Map) {
      throw const FormatException('menu.json scheduledShutdown: 객체 필요');
    }
    final json = Map<String, dynamic>.from(raw);

    final rawEnabled = json['enabled'];
    if (rawEnabled != null && rawEnabled is! bool) {
      throw const FormatException(
        'menu.json scheduledShutdown.enabled: bool 필요',
      );
    }
    final enabled = rawEnabled as bool? ?? defaults.enabled;

    final rawTime = json['time'];
    final String time;
    if (rawTime == null) {
      time = defaults.time;
    } else if (rawTime is! String) {
      throw const FormatException(
        'menu.json scheduledShutdown.time: HH:mm 문자열 필요',
      );
    } else {
      final trimmed = rawTime.trim();
      if (!isValidTime(trimmed)) {
        throw const FormatException(
          'menu.json scheduledShutdown.time: HH:mm (00:00~23:59) 형식 필요',
        );
      }
      time = trimmed;
    }

    return ScheduledShutdownConfig(
      enabled: enabled,
      time: time,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'time': time,
      };

  @override
  bool operator ==(Object other) =>
      other is ScheduledShutdownConfig &&
      enabled == other.enabled &&
      time == other.time;

  @override
  int get hashCode => Object.hash(enabled, time);
}
