import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/reachability.dart';
import '../core/theme/spacing.dart';
import 'blur_sheet.dart';
import 'sondr_error.dart';

/// Holding something of yours to delete it: the press, the haptic as it is
/// recognised, and the frosted question — one structure for every surface
/// that does it. First written for a post on Posts ([DeletablePostCard]);
/// "Your work" holds a photo the same way.

/// A card or a tile that answers a hold. [onHold] null: the hold does
/// nothing. Opaque, so the hold is caught across the whole of [child],
/// transparent regions included; the child's own taps still win.
class HoldToAsk extends StatelessWidget {
  const HoldToAsk({super.key, required this.onHold, required this.child});

  final VoidCallback? onHold;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: onHold == null
          ? null
          : () {
              // Felt as the press is recognised, before the sheet moves:
              // a menu is opening.
              HapticFeedback.mediumImpact();
              onHold!();
            },
      child: child,
    );
  }
}

/// What the answer says while it is being done, in place of "Delete".
const String kDeleting = 'Deleting…';

/// Said when it did not work and what deleted has nothing more exact to
/// say: no connection, or no answer in [kDeleteWait].
const String kCouldNotDelete = "Couldn't delete. Try again.";

/// The longest a delete is waited for. A write with no connection does not
/// fail — it waits for one, for as long as it takes — and the question
/// stood there, dead, until it came.
const Duration kDeleteWait = Duration(seconds: 10);

/// Ask whether to delete, in the frosted view: [title], [body] under it,
/// "Delete", and the sheet's own "Back". [delete] does it and returns the
/// line to show when it did not work, or null when it did — then the
/// question closes. A failure keeps it open, the line above the answer,
/// cleared the moment they try again. While it is being deleted the answer
/// reads "Deleting…" and a second tap does nothing.
///
/// With no connection [delete] is never called: the line says so at once,
/// and nothing is left queued to happen behind their back later.
///
/// What asked may be gone before [delete] finishes — deleting a thing takes
/// it off the screen — so [delete] must not use that widget's `ref`.
Future<void> askToDelete(
  BuildContext context, {
  required String title,
  required String body,
  required Future<String?> Function() delete,
}) {
  String? failure;
  var deleting = false;
  // Taken now, with whatever asked still on the screen.
  final reachable = _reachableFrom(context);
  return showBlurSheet(context, (handle) {
    BlurView question() => BlurView(
      title: title,
      explanation: body,
      // Above the answers, in the app's one error style.
      body: failure == null
          ? null
          : Padding(
              padding: const EdgeInsets.only(bottom: kSpacingBase),
              child: SondrError(failure!, textAlign: TextAlign.center),
            ),
      items: [
        BlurItem(
          label: deleting ? kDeleting : 'Delete',
          onTap: () async {
            if (deleting) return;
            deleting = true;
            failure = null;
            handle.show(question());
            String? said;
            try {
              said = await reachable()
                  ? await delete().timeout(kDeleteWait)
                  : kCouldNotDelete;
            } on TimeoutException {
              said = kCouldNotDelete;
            }
            deleting = false;
            if (said == null) {
              handle.close();
              return;
            }
            failure = said;
            handle.show(question());
          },
        ),
      ],
    );
    return question();
  });
}

/// The app's reachability check, or the plain one where nothing provides
/// it (a bare widget test).
Future<bool> Function() _reachableFrom(BuildContext context) {
  try {
    return ProviderScope.containerOf(context, listen: false).read(reachableProvider);
  } catch (_) {
    return looksOnline;
  }
}
