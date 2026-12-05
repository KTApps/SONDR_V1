import 'package:flutter/material.dart';

/// The top bar's height on the calendar and "Your work".
const double kSondrBarHeight = 52;

/// The bar the calendar has always had: a back chevron at the left, flush
/// with the content edge, and whatever [actions] at the right on the same
/// line — the filter control, or Edit. One bar, so both screens put the
/// chevron and the control in exactly the same places.
PreferredSizeWidget sondrBackBar(
  BuildContext context, {
  List<Widget> actions = const [],
  VoidCallback? onBack,
}) {
  return AppBar(
    backgroundColor: Colors.transparent,
    elevation: 0,
    scrolledUnderElevation: 0,
    toolbarHeight: kSondrBarHeight,
    iconTheme: const IconThemeData(size: 20),
    // Explicit left-aligned back chevron, visually flush with the grid
    // content edge / month label (x=12). Left pad 10 accounts for the
    // glyph's internal whitespace so the visible arrow sits under the "J".
    leadingWidth: 44, // 22 pad + 20 icon + 2 slack
    leading: IconButton(
      key: kSondrBackKey,
      padding: const EdgeInsets.only(left: 22),
      alignment: Alignment.centerLeft,
      constraints: const BoxConstraints(),
      icon: const Icon(Icons.arrow_back_ios_new, size: 20),
      onPressed: onBack ?? () => Navigator.of(context).maybePop(),
    ),
    actions: actions,
  );
}

const Key kSondrBackKey = ValueKey('sondr-back');
