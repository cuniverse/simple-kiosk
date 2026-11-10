/// 화면 보호기 무응답 강제 복구가 반복될 때 앱 재시작 여부를 판단한다.
///
/// 강제 해제 한 번은 일시적인 입력 유실일 수 있다. 짧은 기간에 반복되면 엔진이나
/// 입력 장치 상태가 꼬인 것으로 보고, 사용자가 없는 다음 화면 보호기 진입 시점에
/// 앱을 재시작해 상태를 초기화한다.
class IdleInputRecoveryPolicy {
  /// [window] 안에 이 횟수만큼 강제 복구가 일어나면 재시작을 예약한다.
  final int threshold;
  final Duration window;

  /// 시작 직후의 재시작 반복을 막기 위한 최소 가동 시간.
  final Duration minimumUptime;

  final List<DateTime> _recoveries = [];
  bool _restartPending = false;

  IdleInputRecoveryPolicy({
    this.threshold = 3,
    this.window = const Duration(minutes: 30),
    this.minimumUptime = const Duration(minutes: 10),
  });

  bool get restartPending => _restartPending;

  /// 강제 복구 한 건을 기록하고, 이번 기록으로 재시작이 새로 예약됐으면 true.
  bool recordRecovery(DateTime now) {
    _recoveries
      ..removeWhere((at) => now.difference(at) > window)
      ..add(now);
    if (_restartPending || _recoveries.length < threshold) return false;
    _restartPending = true;
    return true;
  }

  /// 화면 보호기 진입 시점에 재시작해도 되는지 판단한다.
  bool shouldRestartOnIdle({required Duration uptime}) =>
      _restartPending && uptime >= minimumUptime;
}
