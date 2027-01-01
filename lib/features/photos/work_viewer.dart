import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/greyscale_tokens.dart';
import '../../core/utils/figma_scale.dart';
import '../../shared/back_chevron.dart';
import '../../shared/blur_sheet.dart' show kBlurExitTop;
import '../../shared/hold_to_delete.dart';
import '../../shared/sondr_action.dart';
import '../feed/firebase_share_backend.dart' show sharingMilestonesProvider, sharingPhotosProvider;
import '../feed/models/comment.dart';
import '../feed/models/post.dart';
import '../feed/story_builder.dart' show bandSecondsAfter;
import '../feed/widgets/comments_sheet.dart';
import '../feed/widgets/milestone_card.dart';
import '../feed/widgets/session_card.dart';
import '../history/calendar_filter.dart';
import 'capture_flow.dart';
import 'milestone_edit.dart';
import 'models/collage.dart';
import 'models/photo.dart';
import '../tasks/finished.dart';
import '../tasks/tasks_providers.dart';
import '../profile/public_profile.dart' show liveHandle, liveName;
import 'photo_refresh.dart';
import 'your_work.dart';
import 'your_work_screen.dart';

/// Opening something on "Your work": full screen, on a solid background —
/// nothing of the page shows through. A photo as its post's card, what
/// friends said under it, and Close on Home's action line; a milestone as
/// its post, with "See the photos".
///
/// No like button and no counts: Like and Comments are off on the card,
/// and the comments are the newest two themselves, never a number.

const double kWorkCardMargin = 16;
const double kWorkUnderCard = 12;

/// One action's step up from the next, on the action line.
const double kWorkActionStep = 44;

const String kOnlyYou = 'Only you can see this';
const String kSeeAllComments = 'See all comments';
const String kSeeThePhotos = 'See the photos';

Route<void> _solidRoute(WidgetBuilder builder) => PageRouteBuilder<void>(
  opaque: true,
  transitionDuration: const Duration(milliseconds: 180),
  reverseTransitionDuration: const Duration(milliseconds: 180),
  pageBuilder: (context, _, _) => builder(context),
  transitionsBuilder: (_, anim, _, child) =>
      FadeTransition(opacity: anim, child: child),
);

/// Open [photos] at [index]; swipe through them.
Future<void> showWorkPhotos(
  BuildContext context, {
  required List<Photo> photos,
  required int index,
}) {
  if (photos.isEmpty) return Future.value();
  return Navigator.of(context).push(
    _solidRoute((_) => WorkPhotoViewer(photos: photos, index: index)),
  );
}

/// Open a milestone as its post.
Future<void> showWorkMilestone(BuildContext context, WorkMilestone milestone) =>
    Navigator.of(context).push(
      _solidRoute((_) => WorkMilestoneViewer(milestone: milestone)),
    );

/// A photo as a card, before or without its post: what friends saw, or
/// would.
SessionPost photoCardPost(Photo p) => SessionPost(
  id: 'photo-${p.id}',
  authorUid: '',
  author: const PostAuthor(username: '', displayName: ''),
  createdAt: p.capturedAt,
  caption: null,
  photos: [PostPhoto(url: p.photoUrl, storagePath: '')],
  taskName: p.taskName,
  sessionSeconds: p.sessionSeconds,
  bandSeconds: p.cumulativeSeconds == null ? null : bandSecondsAfter(p.cumulativeSeconds!),
);

/// A milestone as a card when it has no post to show: its cover as shared,
/// or its photos.
MilestonePost milestoneCardPost(WorkMilestone m) => MilestonePost(
  id: 'milestone-${m.key}',
  authorUid: '',
  author: const PostAuthor(username: '', displayName: ''),
  createdAt: m.at,
  caption: null,
  photos: [for (final p in m.photos) PostPhoto(url: p.photoUrl, storagePath: '')],
  taskName: m.task.name,
  milestoneHours: m.hours,
  totalHours: m.hours,
  coverUrl: m.collage?.coverUrl,
  thumbUrl: m.collage?.thumbUrl,
);

/// The frame both viewers share: the bar, the page above the action line,
/// and the actions on it — the last of them on Home's own line.
class _ViewerFrame extends StatelessWidget {
  const _ViewerFrame({
    required this.page,
    required this.actions,
    this.barActions = const [],
  });

  final Widget page;

  /// Bottom-up: the first sits on Home's action line, each next one a
  /// step above it.
  final List<Widget> actions;
  final List<Widget> barActions;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final scale = figmaScale(context);
    final lineTop = kBlurExitTop * scale;
    final topOfActions = lineTop - (actions.length - 1) * kWorkActionStep * scale;
    // Where the body starts on the screen, read here: inside the body the
    // bar has already taken the top inset away.
    final bodyTop = MediaQuery.paddingOf(context).top + kSondrBarHeight;
    return Scaffold(
      key: kWorkViewerKey,
      backgroundColor: tokens.background,
      appBar: sondrBackBar(context, actions: barActions),
      body: Stack(
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            // The page stops where the actions begin.
            bottom: 0,
            child: Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                height: topOfActions - bodyTop > 0 ? topOfActions - bodyTop : null,
                child: page,
              ),
            ),
          ),
          for (var i = 0; i < actions.length; i++)
            Positioned(
              top: lineTop - i * kWorkActionStep * scale - bodyTop,
              left: 0,
              right: 0,
              child: Center(child: actions[i]),
            ),
        ],
      ),
    );
  }
}

const Key kWorkViewerKey = ValueKey('work-viewer');

class WorkPhotoViewer extends ConsumerStatefulWidget {
  const WorkPhotoViewer({super.key, required this.photos, required this.index});

  final List<Photo> photos;
  final int index;

  @override
  ConsumerState<WorkPhotoViewer> createState() => _WorkPhotoViewerState();
}

class _WorkPhotoViewerState extends ConsumerState<WorkPhotoViewer> {
  late final List<Photo> _photos = List.of(widget.photos);
  late int _index = widget.index.clamp(0, _photos.length - 1);
  late final PageController _pages = PageController(initialPage: _index);

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  /// The photo as it stands now: shared since it was opened, say.
  Photo _live(Photo p, WorkData? data) =>
      data?.photos.where((x) => x.id == p.id).firstOrNull ?? p;

  Future<void> _delete(Photo photo) async {
    final gone = await askToDeleteWorkPhoto(context, ref, photo);
    if (!gone || !mounted) return;
    setState(() {
      _photos.removeWhere((p) => p.id == photo.id);
      if (_index >= _photos.length) _index = _photos.length - 1;
    });
    // The next photo, or out, when that was the last.
    if (_photos.isEmpty) Navigator.of(context).maybePop();
  }

  Future<void> _share(Photo photo) async {
    final shared = await sharePhotoLater(context, ref, photo);
    if (shared && mounted) invalidatePhotoViews(ref);
  }

  @override
  Widget build(BuildContext context) {
    if (_photos.isEmpty) return const SizedBox.shrink();
    final data = ref.watch(workDataProvider).value;
    final current = _live(_photos[_index.clamp(0, _photos.length - 1)], data);
    final share = photoShare(current, data?.posts);
    // The photos with a share in hand: not offered again until it ends
    // with no post, and no longer "only you" — on their way to friends.
    final sharing = ref.watch(sharingPhotosProvider);
    return _ViewerFrame(
      page: PageView.builder(
        key: kWorkPagesKey,
        controller: _pages,
        itemCount: _photos.length,
        onPageChanged: (i) => setState(() => _index = i),
        itemBuilder: (context, i) {
          final p = _live(_photos[i], data);
          final s = photoShare(p, data?.posts);
          final posts = data?.posts;
          final Post? post = s == WorkShare.linked && posts != null ? posts[p.postId] : null;
          return _Page(
            card: HoldToAsk(
              onHold: () => _delete(p),
              child: SessionCard(
                key: ValueKey('work-card-${p.id}'),
                post: post is SessionPost ? post : photoCardPost(p),
                actions: false,
              ),
            ),
            under: switch (s) {
              WorkShare.linked => _Comments(postId: p.postId!),
              WorkShare.unlinked => null,
              WorkShare.none => sharing.contains(p.id) ? null : const _OnlyYou(),
            },
            position: '${i + 1} of ${_photos.length}',
          );
        },
      ),
      actions: [
        SondrAction(label: 'Close', onPressed: () => Navigator.of(context).maybePop()),
        // In hand: the word stays where Share was, and does nothing.
        if (share == WorkShare.none)
          sharing.contains(current.id)
              ? const SondrAction(label: kSharingLabel, onPressed: null)
              : SondrAction(label: 'Share', onPressed: () => _share(current)),
      ],
    );
  }
}

const Key kWorkPagesKey = ValueKey('work-pages');

/// Where Share was, while a photo's share is on its way.
const String kSharingLabel = 'Sharing…';

class WorkMilestoneViewer extends ConsumerWidget {
  const WorkMilestoneViewer({super.key, required this.milestone});

  final WorkMilestone milestone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(workDataProvider).value;
    // The milestone as it stands now: edited or shared since it was opened.
    final m = data?.milestones.where((x) => x.key == milestone.key).firstOrNull ??
        milestone;
    final share = milestoneShare(m, data?.posts);
    // A share of it in hand: not offered again until that ends with no
    // post, and no longer "only you" — it is on its way to friends.
    final sharing = ref.watch(sharingMilestonesProvider).contains(m.key);
    final posts = data?.posts;
    final Post? post = share == WorkShare.linked && posts != null ? posts[m.collage!.postId] : null;
    return _ViewerFrame(
      barActions: [
        CalendarFilterControl(
          key: kWorkEditKey,
          name: null,
          allLabel: 'Edit',
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => MilestoneEditScreen(task: m.task, bandHours: m.hours),
            ),
          ),
        ),
      ],
      page: _Page(
        card: post is MilestonePost
            ? MilestoneCard(post: post, actions: false)
            : MilestoneCard(post: milestoneCardPost(m), preview: true, actions: false),
        under: switch (share) {
          WorkShare.linked => _Comments(postId: m.collage!.postId!),
          WorkShare.unlinked => null,
          WorkShare.none => sharing ? null : const _OnlyYou(),
        },
      ),
      actions: [
        SondrAction(label: 'Close', onPressed: () => Navigator.of(context).maybePop()),
        if (m.photos.isNotEmpty)
          SondrAction(
            label: kSeeThePhotos,
            onPressed: () => showWorkPhotos(context, photos: m.photos, index: 0),
          ),
        if (share == WorkShare.none && !sharing)
          SondrAction(
            label: 'Share',
            onPressed: () async {
              final shared = await shareMilestoneLater(
                context,
                ref,
                task: m.task,
                milestoneHours: m.hours,
                bandPhotos: m.photos,
                reachedAt: m.at,
              );
              if (shared && context.mounted) invalidatePhotoViews(ref);
            },
          ),
      ],
    );
  }
}

/// Open a finished task as its post (build 123).
Future<void> showWorkFinished(BuildContext context, WorkFinished finished) =>
    Navigator.of(context).push(
      _solidRoute((_) => WorkFinishedViewer(finished: finished)),
    );

/// A finished task as a card when it has no post to show: its photos, its
/// whole time, and what its record says of its days and sessions. A record
/// with none of that (or a task since deleted) simply says less.
FinishedPost finishedCardPost(WorkFinished f) => FinishedPost(
  id: 'finished-${f.taskId}',
  authorUid: '',
  author: const PostAuthor(username: '', displayName: ''),
  createdAt: f.at,
  caption: null,
  photos: [for (final p in f.photos) PostPhoto(url: p.photoUrl, storagePath: '')],
  taskName: f.taskName,
  totalSeconds: f.totalSeconds ?? 0,
  days: f.collage.days,
  sessionCount: f.collage.sessions,
  coverUrl: f.collage.coverUrl,
  thumbUrl: f.collage.thumbUrl,
);

/// A finished task, opened from its tile: its post when it was shared, the
/// card friends would see when it was not — and then Share, the same
/// Arrange and final look it was offered when it was finished.
class WorkFinishedViewer extends ConsumerWidget {
  const WorkFinishedViewer({super.key, required this.finished});

  final WorkFinished finished;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(workDataProvider).value;
    // As it stands now: shared since it was opened.
    final f = data?.finished.where((x) => x.key == finished.key).firstOrNull ??
        finished;
    final share = finishedShare(f, data?.posts);
    final sharing = ref
        .watch(sharingMilestonesProvider)
        .contains('${f.taskId}|${Collage.finishedHours}');
    final posts = data?.posts;
    final Post? post = share == WorkShare.linked && posts != null ? posts[f.collage.postId] : null;
    // Sharing needs the task itself; one deleted since keeps its tile and
    // its photos, and is not offered.
    final task = (ref.watch(tasksProvider).value ?? const [])
        .where((t) => t.id == f.taskId)
        .firstOrNull;
    return _ViewerFrame(
      page: _Page(
        card: post is MilestonePost
            ? MilestoneCard(post: post, actions: false)
            : MilestoneCard(post: finishedCardPost(f), preview: true, actions: false),
        under: switch (share) {
          WorkShare.linked => _Comments(postId: f.collage.postId!),
          WorkShare.unlinked => null,
          WorkShare.none => sharing ? null : const _OnlyYou(),
        },
      ),
      actions: [
        SondrAction(label: 'Close', onPressed: () => Navigator.of(context).maybePop()),
        if (f.photos.isNotEmpty)
          SondrAction(
            label: kSeeThePhotos,
            onPressed: () => showWorkPhotos(context, photos: f.photos, index: 0),
          ),
        if (share == WorkShare.none && !sharing && task != null)
          SondrAction(
            label: 'Share',
            onPressed: () async {
              // Every photo the task has, oldest first, as at the finish.
              final all = [
                for (final p in data?.photos ?? const <Photo>[])
                  if (p.taskId == f.taskId) p,
              ]..sort((a, b) => a.timestamp.compareTo(b.timestamp));
              final shared = await shareFinishedTask(
                context,
                ref,
                task: task,
                stats: FinishedStats(
                  totalSeconds: f.totalSeconds ?? task.totalSeconds,
                  days: f.collage.days ?? task.daysSpanned(f.at),
                  sessions: f.collage.sessions ?? 0,
                  photos: all.length,
                ),
                photos: all,
                finishedAt: f.at,
              );
              if (shared && context.mounted) invalidatePhotoViews(ref);
            },
          ),
      ],
    );
  }
}

const Key kWorkEditKey = ValueKey('work-edit');

/// One page: the card at the feed's width, what is under it, and where it
/// is in the set. Scrolls when a small screen cannot hold it all.
class _Page extends StatelessWidget {
  const _Page({required this.card, this.under, this.position});

  final Widget card;
  final Widget? under;
  final String? position;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: kWorkCardMargin),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          card,
          if (under != null) ...[const SizedBox(height: kWorkUnderCard), under!],
          if (position != null) ...[
            const SizedBox(height: kWorkUnderCard),
            Text(
              position!,
              key: kWorkPositionKey,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelMedium?.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: tokens.textTertiary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

const Key kWorkPositionKey = ValueKey('work-position');

class _OnlyYou extends StatelessWidget {
  const _OnlyYou();

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    return Text(
      kOnlyYou,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        fontSize: 13,
        color: tokens.textTertiary,
      ),
    );
  }
}

/// The name over a comment: the one its author gives now, failing that
/// the handle they hold now, and the comment's own copies until those are
/// known.
String _nameNow(WidgetRef ref, Comment c) {
  final name = liveName(ref, c.authorUid, c.author.displayName);
  if (name.isNotEmpty) return name;
  return liveHandle(ref, c.authorUid, c.author.username).replaceFirst('@', '');
}

/// The newest two comments, oldest of them first, and the way to all of
/// them — the comments sheet Posts opens, reply and delete included.
class _Comments extends ConsumerWidget {
  const _Comments({required this.postId});

  final String postId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final latest = ref.watch(latestCommentsProvider(postId)).value ?? const <Comment>[];
    final style = theme.textTheme.bodyMedium?.copyWith(fontSize: 13);
    return Column(
      key: kWorkCommentsKey,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final c in latest.reversed)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    // Who they are now, not who they were that day.
                    text: _nameNow(ref, c),
                    style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary),
                  ),
                  const TextSpan(text: '  '),
                  TextSpan(text: c.text, style: TextStyle(color: tokens.textSecondary)),
                ],
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () async {
            await showCommentsSheet(context, postId);
            ref.invalidate(latestCommentsProvider(postId));
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Align(
              alignment: Alignment.centerLeft,
              widthFactor: 1,
              child: Text(
                kSeeAllComments,
                style: style?.copyWith(color: tokens.textTertiary),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

const Key kWorkCommentsKey = ValueKey('work-comments');
