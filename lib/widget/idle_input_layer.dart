import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 화면 보호기가 터치를 해제 대신 항목 이동으로 처리했음을 알린다.
///
/// [IdleGate]의 무응답 감시가 정상적인 스와이프를 고장으로 오인하지 않게 한다.
class IdleInputHandledNotification extends Notification {
  final int pointer;

  const IdleInputHandledNotification(this.pointer);
}

/// 순환형 화면 보호기(슬라이드쇼·폴더·갤러리·혼합)의 공용 입력 처리.
///
/// 제스처 인식기 대신 포인터별 원시 이벤트로 판정한다. 인식기는 첫 포인터만
/// 추적하므로 UP이 유실된 포인터 하나가 남으면 이후 탭이 모두 무시되고, 탭과
/// 스와이프 어느 쪽에도 들지 못한 입력은 조용히 버려진다. 이 위젯은 손가락이
/// 떨어지거나 취소될 때마다 독립적으로 판정하며, 분명한 가로 스와이프이고 이동할
/// 항목이 있을 때만 이동하고 그 밖의 모든 입력은 화면 보호기를 해제한다.
class IdleInputLayer extends StatefulWidget {
  /// 가로 스와이프로 인정하는 최소 이동 거리.
  static const double swipeDistance = 40;

  /// 가로 이동이 세로 이동의 이 배수 이상이어야 스와이프로 본다.
  static const double swipeDominance = 1.5;

  /// 이 시간 동안 누르고 있으면 손을 떼기 전에 해제한다. UP이 유실된 터치도
  /// 이 경로로 해제된다.
  static const Duration holdDismissDelay = Duration(milliseconds: 700);

  /// UP이 유실된 포인터 기록이 끝없이 쌓이지 않게 하는 상한.
  static const int maxTrackedContacts = 16;

  final Widget child;
  final VoidCallback onDismiss;

  /// 이전(-1) 또는 다음(1) 항목으로 이동한다. 이동할 항목이 없으면 false.
  final bool Function(int offset) onMove;

  const IdleInputLayer({
    super.key,
    required this.child,
    required this.onDismiss,
    required this.onMove,
  });

  @override
  State<IdleInputLayer> createState() => _IdleInputLayerState();
}

class _Contact {
  final Offset start;
  Offset last;
  Timer? hold;

  _Contact(this.start) : last = start;
}

class _IdleInputLayerState extends State<IdleInputLayer> {
  final Map<int, _Contact> _contacts = {};

  void _onDown(PointerDownEvent event) {
    _contacts.remove(event.pointer)?.hold?.cancel();
    if (_contacts.length >= IdleInputLayer.maxTrackedContacts) _clearContacts();
    final contact = _Contact(event.position);
    contact.hold = Timer(IdleInputLayer.holdDismissDelay, () {
      if (!identical(_contacts[event.pointer], contact)) return;
      // 가로로 움직이는 중이면 스와이프일 수 있으므로 손을 뗄 때 판정한다.
      final delta = contact.last - contact.start;
      if (delta.dx.abs() < kTouchSlop) _dismiss();
    });
    _contacts[event.pointer] = contact;
  }

  void _onMove(PointerMoveEvent event) {
    _contacts[event.pointer]?.last = event.position;
  }

  void _onUp(PointerUpEvent event) => _finish(event.pointer, event.position);

  void _onCancel(PointerCancelEvent event) => _finish(event.pointer, null);

  void _finish(int pointer, Offset? position) {
    // 이 화면 보호기에서 시작하지 않았거나 이미 판정이 끝난 포인터는 무시한다.
    final contact = _contacts.remove(pointer);
    if (contact == null) return;
    contact.hold?.cancel();
    final delta = (position ?? contact.last) - contact.start;
    final isSwipe = delta.dx.abs() >= IdleInputLayer.swipeDistance &&
        delta.dx.abs() >= delta.dy.abs() * IdleInputLayer.swipeDominance;
    if (isSwipe && widget.onMove(delta.dx < 0 ? 1 : -1)) {
      IdleInputHandledNotification(pointer).dispatch(context);
      return;
    }
    _dismiss();
  }

  void _dismiss() {
    // 해제 뒤에도 눌려 있던 다른 손가락의 UP이 다시 해제를 호출하지 않게 한다.
    _clearContacts();
    widget.onDismiss();
  }

  void _clearContacts() {
    for (final contact in _contacts.values) {
      contact.hold?.cancel();
    }
    _contacts.clear();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.onMove(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      widget.onMove(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _clearContacts();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onDown,
        onPointerMove: _onMove,
        onPointerUp: _onUp,
        onPointerCancel: _onCancel,
        child: widget.child,
      ),
    );
  }
}
