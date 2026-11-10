import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../model/idle_config.dart';
import '../service/app_logger.dart';
import 'idle_input_layer.dart';
import 'idle_overlay.dart';

/// 외부 버튼 등에서 대기화면 진입을 요청하기 위한 컨트롤러.
class IdleGateController {
  VoidCallback? _enterIdle;

  /// 연결된 [IdleGate]를 즉시 대기화면으로 전환한다.
  void enterIdle() => _enterIdle?.call();

  void _attach(VoidCallback enterIdle) => _enterIdle = enterIdle;

  void _detach(VoidCallback enterIdle) {
    if (_enterIdle == enterIdle) _enterIdle = null;
  }
}

/// 대기화면(Idle) 진입/종료를 관리하는 게이트 위젯.
///
/// 동작:
/// - [child] 는 항상 그대로 빌드된다(WebView 재생성 방지).
/// - 사용자의 포인터 입력이 [IdleConfig.timeoutSec] 이상 없으면 대기화면을 띄운다.
/// - [IdleConfig.startOnLaunch] 가 `true` 이면 첫 빌드부터 대기화면을 띄운다.
/// - 대기화면 종료 시 [onWake] 가 호출된다(예: 메뉴를 홈으로 리셋).
/// - 대기화면에서 터치가 들어왔는데 해제도 항목 이동도 일어나지 않으면 무응답으로
///   보고 강제로 해제한 뒤 [onInputRecovered] 를 호출한다.
class IdleGate extends StatefulWidget {
  /// 대기화면 진입 직후에는 진입 버튼을 누른 손가락의 UP이 뒤따라 오므로 감시하지 않는다.
  static const Duration inputWatchSettleDelay = Duration(milliseconds: 500);

  /// 손가락이 떨어지거나 취소된 뒤 이 시간 안에 처리되지 않으면 무응답이다.
  static const Duration releaseGrace = Duration(seconds: 1);

  /// 손가락이 닿은 뒤 이 시간 안에 처리되지 않으면 무응답이다(UP 유실 포함).
  static const Duration contactGrace = Duration(seconds: 5);

  final IdleConfig config;
  final Widget child;
  final IdleGateController? controller;

  /// 대기화면이 시작될 때 호출(예: WebView를 홈으로 리셋해두면 잠금화면이 풀릴 때
  /// 깔끔하게 홈에서 시작).
  final VoidCallback? onEnterIdle;

  /// 대기화면이 종료될 때(사용자가 화면을 깨울 때) 호출.
  final VoidCallback? onWake;

  /// 대기화면이 터치에 응답하지 않아 강제로 해제했을 때 [onWake] 뒤에 호출.
  final VoidCallback? onInputRecovered;

  const IdleGate({
    super.key,
    required this.config,
    required this.child,
    this.controller,
    this.onEnterIdle,
    this.onWake,
    this.onInputRecovered,
  });

  @override
  State<IdleGate> createState() => _IdleGateState();
}

class _IdleGateState extends State<IdleGate> {
  late bool _idle;
  Timer? _timer;
  Timer? _activityThrottleTimer;
  static const Duration _activityTimerResetInterval =
      Duration(milliseconds: 250);

  // 대기화면 무응답 감시 상태.
  final Stopwatch _idleElapsed = Stopwatch();
  final Set<int> _handledPointers = {};
  Timer? _inputWatchSettleTimer;
  Timer? _inputWatchTimer;
  bool _inputWatchReady = false;
  bool _inputWatchIsRelease = false;
  String _inputWatchCause = '';

  @override
  void initState() {
    super.initState();
    // 시작 화면보호기는 첫 프레임 뒤에 전환하지 않고 최초 프레임부터 표시한다.
    // Windows 네이티브 WebView가 생성되는 도중 화면보호기 진입 콜백이 WebView를
    // 교체하면 플랫폼 뷰 초기화가 dispose 된 State를 참조할 수 있다.
    _idle = widget.config.isUsable && widget.config.startOnLaunch;
    widget.controller?._attach(_enterIdle);
    // 히트 테스트와 무관하게 모든 포인터 이벤트를 본다. 다이얼로그 위의 터치도
    // 사용자 활동으로 세고, 대기화면이 받지 못한 터치도 감시할 수 있다.
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointerEvent);
    if (_idle) {
      _startIdleInputWatch();
      // 부모의 세션 정리 작업만 첫 프레임 뒤에 알린다. 화면보호기 자체는 이미
      // 표시 중이므로 _enterIdle()로 다시 상태를 바꾸지 않는다.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_idle) return;
        widget.onEnterIdle?.call();
      });
    } else {
      _resetTimer();
    }
  }

  @override
  void didUpdateWidget(covariant IdleGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(_enterIdle);
      widget.controller?._attach(_enterIdle);
    }
    if (oldWidget.config.timeoutSec != widget.config.timeoutSec ||
        oldWidget.config.enabled != widget.config.enabled) {
      _resetTimer();
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(_enterIdle);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointerEvent);
    _timer?.cancel();
    _activityThrottleTimer?.cancel();
    _inputWatchTimer?.cancel();
    _inputWatchSettleTimer?.cancel();
    super.dispose();
  }

  void _enterIdle() {
    if (!widget.config.isUsable) return;
    _timer?.cancel();
    if (!_idle) {
      _activityThrottleTimer?.cancel();
      _startIdleInputWatch();
      setState(() => _idle = true);
      widget.onEnterIdle?.call();
    }
  }

  void _wake() {
    _clearInputWatch();
    if (!_idle) {
      _resetTimer();
      return;
    }
    _idleElapsed.stop();
    // 현장에서 "터치했는데 안 풀렸다"는 시각에 이 기록도 감시 경고도 없으면
    // 터치가 앱까지 전달되지 않은 것이다(OS·드라이버·패널).
    AppLogger.info(
      LogCategory.app,
      'Idle wake after ${_idleElapsed.elapsed.inSeconds}s',
    );
    _inputWatchSettleTimer?.cancel();
    _inputWatchReady = false;
    setState(() => _idle = false);
    widget.onWake?.call();
    _resetTimer();
  }

  void _onPointerEvent(PointerEvent event) {
    if (!_idle) {
      if (event is PointerDownEvent ||
          event is PointerMoveEvent ||
          event is PointerSignalEvent) {
        _onUserActivity();
      }
      return;
    }
    if (!_inputWatchReady) return;
    if (event is PointerDownEvent) {
      _armInputWatch(release: false, cause: 'down#${event.pointer}');
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      // 스와이프로 항목을 넘긴 포인터의 UP은 이미 처리된 입력이다.
      if (_handledPointers.remove(event.pointer)) return;
      _armInputWatch(
        release: true,
        cause: '${event is PointerUpEvent ? 'up' : 'cancel'}#${event.pointer}',
      );
    }
  }

  void _startIdleInputWatch() {
    _clearInputWatch();
    _idleElapsed
      ..reset()
      ..start();
    _inputWatchReady = false;
    _inputWatchSettleTimer?.cancel();
    _inputWatchSettleTimer = Timer(IdleGate.inputWatchSettleDelay, () {
      _inputWatchReady = _idle;
    });
  }

  /// 이미 걸린 감시는 뒤로 미루지 않는다. 접촉 감시(긴 기한)가 걸려 있을 때
  /// 손가락이 떨어지면 짧은 기한으로만 바꾼다.
  void _armInputWatch({required bool release, required String cause}) {
    if (_inputWatchTimer != null && (_inputWatchIsRelease || !release)) return;
    _inputWatchTimer?.cancel();
    _inputWatchIsRelease = release;
    _inputWatchCause = cause;
    _inputWatchTimer = Timer(
      release ? IdleGate.releaseGrace : IdleGate.contactGrace,
      _onInputWatchExpired,
    );
  }

  void _clearInputWatch() {
    _inputWatchTimer?.cancel();
    _inputWatchTimer = null;
    _handledPointers.clear();
  }

  bool _onIdleInputHandled(IdleInputHandledNotification notification) {
    _clearInputWatch();
    _handledPointers.add(notification.pointer);
    return true;
  }

  void _onInputWatchExpired() {
    _inputWatchTimer = null;
    if (!mounted || !_idle) return;
    AppLogger.warning(
      LogCategory.app,
      'Idle input watchdog: pointer event ($_inputWatchCause) was not handled '
      'by the screen saver (modes=${widget.config.modes.map((mode) => mode.name).join(',')}, '
      'idleFor=${_idleElapsed.elapsed.inSeconds}s); forcing wake.',
    );
    _wake();
    widget.onInputRecovered?.call();
  }

  void _resetTimer() {
    _timer?.cancel();
    if (!widget.config.isUsable) return;
    final sec = widget.config.timeoutSec;
    if (sec <= 0) return; // 무입력 진입 비활성.
    _timer = Timer(Duration(seconds: sec), () {
      if (!mounted) return;
      _enterIdle();
    });
  }

  /// 사용자의 포인터 입력이 있을 때 호출. 대기화면이 떠 있지 않을 때만 타이머 리셋.
  /// 다이얼로그처럼 [child] 밖에 그려진 화면의 입력도 포함한다.
  void _onUserActivity() {
    if (_idle) return;
    // 연속 입력마다 타이머를 다시 만들지 않도록 짧은 간격으로 묶는다.
    if (_activityThrottleTimer?.isActive ?? false) return;
    _activityThrottleTimer = Timer(_activityTimerResetInterval, () {});
    _resetTimer();
  }

  @override
  Widget build(BuildContext context) {
    // 사용자 활동은 [_onPointerEvent] 전역 경로에서 감지하므로 자식은 그대로 둔다.
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (_idle && widget.config.isUsable)
          Positioned.fill(
            child: NotificationListener<IdleInputHandledNotification>(
              onNotification: _onIdleInputHandled,
              child: IdleOverlay(
                config: widget.config,
                onDismiss: _wake,
              ),
            ),
          ),
      ],
    );
  }
}
