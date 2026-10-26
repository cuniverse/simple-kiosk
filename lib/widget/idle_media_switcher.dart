import 'package:flutter/material.dart';

/// A -> B -> A during a fade must give the returning A a new transition key.
class IdleMediaSwitcher extends StatefulWidget {
  final Widget child;
  final Duration duration;

  const IdleMediaSwitcher(
      {super.key,
      required this.child,
      this.duration = const Duration(milliseconds: 650)});

  @override
  State<IdleMediaSwitcher> createState() => _IdleMediaSwitcherState();
}

class _IdleMediaSwitcherState extends State<IdleMediaSwitcher> {
  int _generation = 0;

  @override
  void didUpdateWidget(covariant IdleMediaSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!Widget.canUpdate(oldWidget.child, widget.child)) _generation++;
  }

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: widget.duration,
        child: KeyedSubtree(key: ValueKey(_generation), child: widget.child),
      );
}
