import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Marks a region whose sideways drags are its own — a photo pager, a strip
/// of tiles, the dial's centre — so the shell's tab swipe never starts there.
///
/// Not left to the gesture arena. A row with too few tiles to scroll has no
/// drag recognizer at all, and a handler that is null for the moment (the
/// dial's centre during a paused session) has none either; a drag begun on
/// one of those would otherwise fall through and change the tab. The shell
/// reads this mark at pointer-down and stays out of the arena altogether, so
/// the region keeps the drag at its first item and at its last as well.
///
/// Translucent: it joins the hit path wherever the pointer is inside it —
/// the gap between two tiles included — and changes nothing about what else
/// is hit.
class OwnsSidewaysDrag extends StatelessWidget {
  const OwnsSidewaysDrag({super.key, required this.child});

  final Widget child;

  static const Object _mark = Object();

  /// Whether a pointer at [position] landed in a marked region.
  static bool claims(Offset position, int viewId) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, position, viewId);
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderMetaData && identical(target.metaData, _mark)) {
        return true;
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => MetaData(
    metaData: _mark,
    behavior: HitTestBehavior.translucent,
    child: child,
  );
}
