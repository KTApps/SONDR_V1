import 'package:flutter/material.dart';

import '../../core/theme/greyscale_tokens.dart';
import '../../core/utils/figma_scale.dart';
import '../../shared/blur_sheet.dart';
import '../../shared/sondr_action.dart';
import '../shell/how_it_works.dart';
import '../shell/main_shell.dart';
import '../timer/home_metrics.dart';
import 'first_run.dart';

/// Where the copy block starts, from the top of the screen.
const double kFirstRunCopyTop = 176;

/// Between two lines, and the extra under the title.
const double kFirstRunLineGap = 18;
const double kFirstRunTitleExtra = 6;

/// Between the hint and the tab names under it.
const double kFirstRunHintGap = 12;

/// The least room between the end of the copy and Continue's word.
const double kFirstRunContinueGap = 24;

/// Where Continue's box goes: on Home's action [line] whenever the copy
/// ends at least [gap] above the word, else [gap] under the copy. Pure, so
/// the rule is tested on its own.
double continueTop({
  required double copyBottom,
  required double line,
  required double textInset,
  required double gap,
}) {
  final word = line + textInset;
  if (copyBottom + gap <= word) return line;
  return copyBottom + gap - textInset;
}

/// The copy block's height at [width], as the screen draws it.
double firstRunCopyHeight(BuildContext context, FirstRunView view, double width) {
  final scale = figmaScale(context);
  final scaler = MediaQuery.textScalerOf(context);
  double measure(String text, TextStyle? style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout(maxWidth: width);
    final h = painter.height;
    painter.dispose();
    return h;
  }

  final body = howToLineStyle(context);
  var h = measure(view.title, blurTitleStyle(context)) +
      (kFirstRunLineGap + kFirstRunTitleExtra) * scale;
  for (var i = 0; i < view.lines.length; i++) {
    if (i > 0) h += kFirstRunLineGap * scale;
    h += measure(view.lines[i], body);
  }
  return h;
}

const Key kFirstRunScrollKey = ValueKey('first-run-scroll');

const String kFirstRunHint = 'Hold any of these to see how that screen works.';

/// Onboarding, or "What's new": a title, a few lines, Continue, and the
/// three tab names where the tab bar will be. Full screen, no tab bar.
class FirstRunScreen extends StatelessWidget {
  const FirstRunScreen({
    super.key,
    required this.view,
    required this.onContinue,
  });

  final FirstRunView view;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);
    // The how-to sheets' own type: their title, and their line.
    final body = howToLineStyle(context);

    final width = MediaQuery.sizeOf(context).width;
    final copy = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          view.title,
          key: kFirstRunTitleKey,
          style: blurTitleStyle(context),
        ),
        SizedBox(
          height: (kFirstRunLineGap + kFirstRunTitleExtra) * scale,
        ),
        for (var i = 0; i < view.lines.length; i++) ...[
          if (i > 0) SizedBox(height: kFirstRunLineGap * scale),
          Text(
            view.lines[i],
            style: body?.copyWith(
              // The first line says what Sondr is; the rest, how.
              color: i == 0 ? tokens.textPrimary : tokens.textSecondary,
            ),
          ),
        ],
      ],
    );
    final continueAction = SondrAction(
      key: kFirstRunContinueKey,
      label: 'Continue',
      onPressed: onContinue,
    );

    return Scaffold(
      backgroundColor: tokens.background,
      body: LayoutBuilder(
        builder: (context, c) {
          // Where the copy ends, measured as it is drawn: the same styles,
          // the same width, the reader's text size.
          final copyBottom = kFirstRunCopyTop * scale +
              firstRunCopyHeight(context, view, width - 48 * scale);
          final at = continueTop(
            copyBottom: copyBottom,
            line: kHomeActionTop * scale,
            textInset: SondrAction.verticalPad * scale,
            gap: kFirstRunContinueGap * scale,
          );
          final height = at + SondrAction.heightOf(context) + kFirstRunContinueGap * scale;
          final page = SizedBox(
            height: height > c.maxHeight ? height : c.maxHeight,
            child: Stack(
              children: [
                Positioned(
                  top: kFirstRunCopyTop * scale,
                  left: 24 * scale,
                  right: 24 * scale,
                  child: copy,
                ),
                Positioned(
                  // Home's Pause and Stop row's top, so Continue is on that
                  // line — unless the copy reaches it.
                  top: at,
                  left: 0,
                  right: 0,
                  child: Center(child: continueAction),
                ),
              ],
            ),
          );
          // Scrolls only when the copy has pushed Continue past the
          // screen's foot: top-anchored, as Profile is at a large size.
          if (height <= c.maxHeight) return page;
          return SingleChildScrollView(
            key: kFirstRunScrollKey,
            physics: const ClampingScrollPhysics(),
            child: page,
          );
        },
      ),
      // In the tab bar's own slot, so the names land where its labels do.
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 24 * scale),
            child: Text(
              kFirstRunHint,
              key: kFirstRunHintKey,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 13 * scale,
                color: tokens.textSecondary,
              ),
            ),
          ),
          SizedBox(height: kFirstRunHintGap * scale),
          const TextTabBar.names(key: kFirstRunTabNamesKey),
        ],
      ),
    );
  }
}

const Key kFirstRunTitleKey = ValueKey('first-run-title');
const Key kFirstRunContinueKey = ValueKey('first-run-continue');
const Key kFirstRunHintKey = ValueKey('first-run-hint');
const Key kFirstRunTabNamesKey = ValueKey('first-run-tab-names');
