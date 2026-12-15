import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/backend.dart';
import '../../reports/report.dart';
import '../../../core/debug_tools.dart';
import '../../../shared/hold_to_delete.dart';
import '../../reports/report_flow.dart';
import '../models/post.dart';
import '../share_progress.dart';
import '../posts_repository.dart';

/// A feed card that answers a long-press.
///
/// Your own post asks whether to delete it; somebody else's goes straight
/// to the reasons for reporting it — a list of two answers to choose
/// between "report" and nothing was a step that answered itself.
///
/// The question is the app's frosted view rather than a panel over the
/// card. A card-sized overlay could not hold a sentence without
/// overflowing a slim session card, and an answer to "delete this?"
/// should not land where the finger that asked it was.
/// What the question says when the deleting failed. A card still
/// standing was taken as the message, and it is not one: a post that
/// refuses to go looks exactly like a tap that missed.
const String kDeleteFailed = 'Couldn’t delete. Try again.';

class DeletablePostCard extends ConsumerStatefulWidget {
  const DeletablePostCard({
    super.key,
    required this.post,
    required this.child,
    this.onDelete,
  });

  final Post post;
  final Widget child;

  /// Test seam. Defaults to `postsRepository.deletePost`; production passes none.
  final Future<void> Function(Post)? onDelete;

  @override
  ConsumerState<DeletablePostCard> createState() => _DeletablePostCardState();
}

class _DeletablePostCardState extends ConsumerState<DeletablePostCard> {
  bool _busy = false;

  /// What the question says. Truthful about what deleting actually
  /// reaches: the post and the copies of its photos that went out with
  /// it, and nothing in the gallery or the hours.
  static const String kDeletePostTitle = 'Delete this post?';
  static const String kDeletePostBody =
      'It will be removed from your friends\' feeds. Your photos and your '
      "logged time stay. This can't be undone.";

  /// Ask, and stay open to say so if it does not work. The line clears
  /// the moment they try again. The shared question every hold-to-delete
  /// asks: see [askToDelete].
  ///
  /// Everything the delete needs is taken here, while the card is certainly
  /// on screen. Firestore takes the post off the feed the moment the delete
  /// is written, before the server has answered, so by the time there is
  /// anything to say this card is gone and its `ref` throws — which once
  /// left the question standing over a post that had been deleted.
  Future<void> _confirmDelete() {
    final container = ProviderScope.containerOf(context, listen: false);
    final post = widget.post;
    final onDelete = widget.onDelete;
    return askToDelete(
      context,
      title: kDeletePostTitle,
      body: kDeletePostBody,
      delete: () => _delete(container, post, onDelete),
    );
  }

  /// Deletes, and returns the line to show when it did not work. Never
  /// reads `ref` or `widget`: see [_confirmDelete].
  Future<String?> _delete(
    ProviderContainer container,
    Post post,
    Future<void> Function(Post)? onDelete,
  ) async {
    _setBusy(true);
    try {
      if (onDelete != null) {
        await onDelete(post);
      } else {
        final repo = container.read(postsRepositoryProvider);
        if (repo == null) throw StateError('not signed in');
        await repo.deletePost(post);
      }
      // Said on the Feed, wherever this was done from.
      container.read(postDeletedProvider.notifier).say();
      return null;
    } catch (e) {
      debugPrint('SONDR delete post error: $e');
      final code = e is FirebaseException ? e.code : '${e.runtimeType}';
      return container.read(debugToolsProvider)
          ? '$kDeleteFailed ($code)'
          : kDeleteFailed;
    } finally {
      _setBusy(false);
    }
  }

  void _setBusy(bool busy) {
    if (mounted) setState(() => _busy = busy);
  }

  /// Whose post this is, which decides what the long-press offers.
  bool _own = false;

  @override
  Widget build(BuildContext context) {
    final uid = ref.watch(currentUidProvider);
    _own = uid != null && widget.post.authorUid == uid;

    // Every post answers a hold; what it asks depends on whose it is. The
    // question is the frosted view the whole app asks on now, not a panel
    // over the card: a card-sized overlay could not hold a sentence without
    // overflowing a slim session card, and the answer to "delete this?"
    // belongs nowhere near the thing it is about.
    return HoldToAsk(
      onHold: _busy || uid == null ? null : (_own ? _confirmDelete : _report),
      child: widget.child,
    );
  }

  /// Report someone else's post: ask why, send, and let the feed drop it.
  /// Straight to the reasons: a long-press on somebody else's post has
  /// one thing it can mean, and a list of two answers to say it with was
  /// a step that answered itself.
  Future<void> _report() async {
    setState(() => _busy = true);
    await reportThing(
      context,
      ref,
      type: ReportTarget.post,
      targetKey: widget.post.id,
      targetOwnerUid: widget.post.authorUid,
      title: reportTitle(ReportTarget.post),
    );
    if (mounted) setState(() => _busy = false);
  }


}
