import 'package:flutter/material.dart';

import '../core/theme/greyscale_tokens.dart';
import '../core/utils/figma_scale.dart';

/// The size of an action that sits INSIDE a row of body text — Friends'
/// Add / Accept / Decline / Remove / Block, a comment's Delete. Matches the
/// comment body (13 / w700) so the action reads as part of its row rather
/// than louder than the thing it acts on.
const double kRowActionSize = 13;

/// Sondr's one text action.
///
/// Every tappable label in the app uses this — Start, Stop, Enable, Not now —
/// so the controls read as a single system. Plain text in the standard action
/// style (15 / bold / [GreyscaleTokens.textPrimary]): no glyph, no border, no
/// fill, no tracking, no uppercase, no bespoke weight. Actions are uniform and
/// hierarchy comes from position, never from weight or tone (see DESIGN.md).
///
/// Built from a [GestureDetector] rather than a Material button so the app owns
/// its own component. The padding is the tap target — the text alone would be
/// too small a hit area.
class SondrAction extends StatelessWidget {
  const SondrAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.supporting = false,
    this.weight,
    this.fontSize = 15,
  });

  final String label;
  final VoidCallback? onPressed;

  /// An exit or low-priority action — Sign out, and later Remove / Block /
  /// Delete. Grey and regular weight so it sits below the primary actions,
  /// which stay white and bold. Same size and the same tap target: only the
  /// tone and the weight change (see DESIGN.md).
  final bool supporting;

  /// Overrides the action's weight. Used where an action has to match the
  /// text it sits beside — a swipe tray's Remove reads as part of the row,
  /// and Post stays bold while greying out.
  final FontWeight? weight;

  /// Reference-canvas size. The default is the standard action size; actions
  /// embedded in a row pass [kRowActionSize]. Every other caller is
  /// unaffected.
  final double fontSize;

  /// An action with no [onPressed] is inert, and has to look it.
  ///
  /// Tone carries it, as everywhere else: [GreyscaleTokens.textTertiary],
  /// a step below even the supporting grey. The WEIGHT is deliberately left
  /// alone so the label keeps its metrics — a disabled action must not
  /// change size and shift whatever sits under it.
  ///
  /// [supporting] OUTRANKS this. An action that is already declared quiet
  /// says what it needs to at the supporting grey, and dimming it a second
  /// time for being unavailable only makes it hard to read — the comments
  /// composer's Post, grey until there is something to send, is the case
  /// this exists for.
  bool get _disabled => onPressed == null;

  /// The tap target's reach above and below the label, on the reference
  /// canvas.
  static const double _verticalPad = 12;

  /// [_verticalPad], for a layout that places an action by its word.
  static const double verticalPad = _verticalPad;

  /// How tall an action of [fontSize] stands in [context] — its label at
  /// the user's text size plus the tap padding either side. For a layout
  /// that has to make room for the action before it is laid out: the
  /// comments composer pads its field so the word never pushes it about.
  static double heightOf(BuildContext context, {double fontSize = 15}) {
    final scale = figmaScale(context);
    final painter = TextPainter(
      text: TextSpan(
        text: 'Post',
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          fontSize: fontSize * scale,
          fontWeight: FontWeight.w700,
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final height = painter.height;
    painter.dispose();
    return height + 2 * _verticalPad * scale;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onPressed,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 20 * scale,
          vertical: _verticalPad * scale,
        ),
        child: Text(
          label,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontSize: fontSize * scale,
            fontWeight:
                weight ?? (supporting ? FontWeight.w400 : FontWeight.w700),
            color: supporting
                ? tokens.textSecondary
                : (_disabled ? tokens.textTertiary : tokens.textPrimary),
          ),
        ),
      ),
    );
  }
}

/// Two [SondrAction]s side by side, separated by space alone.
///
/// Used wherever a control offers a choice — "Pause / Stop" while a session
/// runs, "Resume / Stop" while it is paused, and the same treatment anywhere else
/// a pair of text actions sit together. Nothing is drawn between them: the gap
/// is wide enough that the two labels read as separate buttons rather than one
/// phrase, which is the job a divider would otherwise do.
///
/// The spacing is symmetrical whatever the labels are — each action's own
/// padding either side of a shared central gap, which sits in the middle of
/// the width the pair is given.
class SondrActionPair extends StatelessWidget {
  const SondrActionPair({
    super.key,
    required this.firstLabel,
    required this.onFirst,
    required this.secondLabel,
    required this.onSecond,
  });

  final String firstLabel;
  final VoidCallback? onFirst;
  final String secondLabel;
  final VoidCallback? onSecond;

  /// Extra space between the pair, over and above each action's own padding.
  /// Public so a pair that cannot use this widget — one whose two actions
  /// are not equals — still sits at the same distance.
  static const double gap = 16;

  @override
  Widget build(BuildContext context) {
    final scale = figmaScale(context);

    // Anchored on the gap, not centred as a whole: the gap is the middle of
    // the width it is given, the first action ends against it and the
    // second begins after it. So a label that changes — Pause to Resume —
    // grows away from the middle and the other action does not move.
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: SondrAction(label: firstLabel, onPressed: onFirst),
          ),
        ),
        // On top of each action's own 20 of padding, so the labels sit 56
        // apart — enough to read as two buttons with nothing drawn between.
        SizedBox(width: gap * scale),
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: SondrAction(label: secondLabel, onPressed: onSecond),
          ),
        ),
      ],
    );
  }
}
