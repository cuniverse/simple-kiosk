import 'package:flutter_test/flutter_test.dart';
import 'package:simple_kiosk/service/idle_input_recovery_policy.dart';

void main() {
  final start = DateTime(2026, 11, 11, 9);
  const longUptime = Duration(hours: 1);

  test('a single forced wake does not schedule a restart', () {
    final policy = IdleInputRecoveryPolicy();
    expect(policy.recordRecovery(start), isFalse);
    expect(policy.shouldRestartOnIdle(uptime: longUptime), isFalse);
  });

  test('repeated forced wakes inside the window schedule one restart', () {
    final policy = IdleInputRecoveryPolicy();
    expect(policy.recordRecovery(start), isFalse);
    expect(
        policy.recordRecovery(start.add(const Duration(minutes: 5))), isFalse);
    expect(
        policy.recordRecovery(start.add(const Duration(minutes: 10))), isTrue);
    // 이미 예약된 뒤에는 다시 알리지 않는다.
    expect(
        policy.recordRecovery(start.add(const Duration(minutes: 11))), isFalse);
    expect(policy.shouldRestartOnIdle(uptime: longUptime), isTrue);
  });

  test('forced wakes spread beyond the window do not schedule a restart', () {
    final policy = IdleInputRecoveryPolicy();
    for (var i = 0; i < 6; i++) {
      expect(
        policy.recordRecovery(start.add(Duration(minutes: 20 * i))),
        isFalse,
      );
    }
    expect(policy.restartPending, isFalse);
  });

  test('a restart waits for the minimum uptime', () {
    final policy = IdleInputRecoveryPolicy();
    for (var i = 0; i < 3; i++) {
      policy.recordRecovery(start.add(Duration(seconds: i)));
    }
    expect(policy.shouldRestartOnIdle(uptime: const Duration(minutes: 2)),
        isFalse);
    expect(policy.shouldRestartOnIdle(uptime: const Duration(minutes: 10)),
        isTrue);
  });
}
