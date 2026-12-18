import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/greyscale_tokens.dart';
import '../../core/utils/date.dart';
import '../../shared/back_chevron.dart';
import '../../shared/cached_photo.dart';
import '../../shared/hold_to_delete.dart';
import '../feed/widgets/milestone_cover.dart';
import '../feed/widgets/post_chrome.dart' show kTextShadows;
import '../history/calendar_filter.dart';
import '../tasks/models/task.dart';
import '../tasks/tasks_providers.dart';
import 'delete_photo.dart';
import 'models/photo.dart';
import 'work_viewer.dart';
import 'your_work.dart';

/// "Your work": every photo and every milestone, as one story, newest
/// first, by month — a milestone where it happened among the photos.
///
/// Replaces the Milestones page (both its tabs) and the page each
/// milestone had. The header is the calendar's: the same back chevron and
/// the same control, in the same places, here choosing one task. The
/// choice lives on this screen, so leaving resets it.

const double kWorkGutter = 24;
const double kWorkTileGap = 8;
const double kWorkRadius = 13;
const double kWorkMilestoneSize = 180;
const double kWorkRingSize = 56;
const double kWorkRingStroke = 4;
const double kWorkHeadingGap = 12;
const double kWorkMonthGap = 24;

/// Between a milestone and the photos around it.
const double kWorkBlockGap = 12;

/// Under the milestone's square, before its words.
const double kWorkMilestoneTextGap = 10;

const String kWorkEmpty = 'No photos yet.';
const String kWorkChooseTitle = 'Choose a task';
const String kSharedLabel = 'Shared';

/// What holding a photo asks.
const String kDeleteWorkPhotoTitle = 'Delete this photo?';
const String kDeleteWorkPhotoBody = "It stays in any post you've already shared it in.";

/// Ask, then delete [photo] the way deleting a photo always has: the photo
/// and its file, and its place in its milestone's collage. Posts it went
/// into keep their own copies. Returns whether it went. The question is
/// the one every hold-to-delete asks ([askToDelete]).
Future<bool> askToDeleteWorkPhoto(
  BuildContext context,
  WidgetRef ref,
  Photo photo,
) async {
  var deleted = false;
  // Taken now: the tile that asked leaves the grid as the delete starts,
  // and a second try through its `ref` could only fail.
  final container = ProviderScope.containerOf(context, listen: false);
  await askToDelete(
    context,
    title: kDeleteWorkPhotoTitle,
    body: kDeleteWorkPhotoBody,
    delete: () async {
      try {
        await deletePhotoEverywhereIn(container, photo);
        deleted = true;
        return null;
      } catch (e) {
        debugPrint('SONDR your work: delete failed ($e)');
        return kCouldNotDelete;
      }
    },
  );
  return deleted;
}

class YourWorkScreen extends ConsumerStatefulWidget {
  const YourWorkScreen({super.key, this.initialTaskId});

  /// A task chosen on the way in — an in-progress ring on Profile.
  final String? initialTaskId;

  @override
  ConsumerState<YourWorkScreen> createState() => _YourWorkScreenState();
}

class _YourWorkScreenState extends ConsumerState<YourWorkScreen> {
  late String? _taskId = widget.initialTaskId;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final tasks = ref.watch(tasksProvider).value ?? const <Task>[];
    final task = _taskId == null
        ? null
        : tasks.where((t) => t.id == _taskId).firstOrNull;
    // A task that has gone is no choice at all.
    final taskId = task?.id;
    final data = ref.watch(workDataProvider);

    final months = data.value == null
        ? const <WorkMonth>[]
        : workMonths(
            photos: data.value!.photos,
            milestones: data.value!.milestones,
            tasks: tasks,
            taskId: taskId,
          );
    final inView = [for (final m in months) ...m.photos];

    return Scaffold(
      backgroundColor: tokens.background,
      appBar: sondrBackBar(
        context,
        actions: [
          CalendarFilterControl(
            name: task?.name,
            onTap: () => showTaskChoiceSheet(
              context,
              ref,
              title: kWorkChooseTitle,
              current: taskId,
              onChanged: (id) {
                if (mounted) setState(() => _taskId = id);
              },
            ),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: !data.hasValue
            ? const SizedBox.shrink()
            : months.isEmpty
            ? Padding(
                padding: const EdgeInsets.fromLTRB(kWorkGutter, 8, kWorkGutter, 0),
                child: Text(
                  kWorkEmpty,
                  key: kWorkEmptyKey,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: 13,
                    color: tokens.textSecondary,
                  ),
                ),
              )
            : ListView.builder(
                key: kWorkListKey,
                padding: const EdgeInsets.only(top: 8, bottom: 32),
                itemCount: months.length,
                itemBuilder: (context, i) => _MonthBlock(
                  month: months[i],
                  data: data.value!,
                  inView: inView,
                  last: i == months.length - 1,
                ),
              ),
      ),
    );
  }
}

const Key kWorkListKey = ValueKey('work-list');
const Key kWorkEmptyKey = ValueKey('work-empty');

class _MonthBlock extends StatelessWidget {
  const _MonthBlock({
    required this.month,
    required this.data,
    required this.inView,
    required this.last,
  });

  final WorkMonth month;
  final WorkData data;
  final List<Photo> inView;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);

    // Runs of photos between milestones.
    final blocks = <Widget>[];
    var run = <Photo>[];
    void flush() {
      if (run.isEmpty) return;
      if (blocks.isNotEmpty) blocks.add(const SizedBox(height: kWorkBlockGap));
      blocks.add(_PhotoGrid(photos: run, data: data, inView: inView));
      run = [];
    }

    for (final item in month.items) {
      switch (item) {
        case WorkPhotoItem(:final photo):
          run.add(photo);
        case WorkMilestoneItem(:final milestone):
          flush();
          if (blocks.isNotEmpty) blocks.add(const SizedBox(height: kWorkBlockGap));
          blocks.add(_MilestoneBlock(milestone: milestone, data: data));
      }
    }
    flush();

    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : kWorkMonthGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: kWorkGutter),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  '${DayKey.monthName(month.month.month)} ${month.month.year}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: tokens.textPrimary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    month.summary,
                    key: ValueKey('work-summary-${month.month.year}-${month.month.month}'),
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: kWorkHeadingGap),
          ...blocks,
        ],
      ),
    );
  }
}

class _PhotoGrid extends ConsumerWidget {
  const _PhotoGrid({required this.photos, required this.data, required this.inView});

  final List<Photo> photos;
  final WorkData data;
  final List<Photo> inView;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: kWorkGutter),
      child: LayoutBuilder(
        builder: (context, c) {
          final w = (c.maxWidth - 2 * kWorkTileGap) / 3;
          return Wrap(
            spacing: kWorkTileGap,
            runSpacing: kWorkTileGap,
            children: [
              for (final p in photos)
                SizedBox(
                  width: w,
                  height: w * 4 / 3,
                  child: HoldToAsk(
                    onHold: () => askToDeleteWorkPhoto(context, ref, p),
                    child: GestureDetector(
                      key: ValueKey('work-photo-${p.id}'),
                      onTap: () => showWorkPhotos(
                        context,
                        photos: inView,
                        index: math.max(0, inView.indexWhere((x) => x.id == p.id)),
                      ),
                      child: WorkPhotoTile(
                        photo: p,
                        shared: photoShare(p, data.posts) != WorkShare.none,
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// One photo on the page: 3:4, rounded, and — when it was shared — a soft
/// scrim at its foot with "Shared".
class WorkPhotoTile extends StatelessWidget {
  const WorkPhotoTile({super.key, required this.photo, required this.shared});

  final Photo photo;
  final bool shared;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(kWorkRadius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          SondrPhoto(
            url: photo.photoUrl,
            placeholder: (_) => ColoredBox(color: tokens.ringTrack),
            error: (_) => ColoredBox(color: tokens.ringTrack),
          ),
          if (shared) ...[
            const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0.6, 1],
                    colors: [Color(0x00000000), Color(0x73000000)],
                  ),
                ),
              ),
            ),
            const Positioned(
              left: 8,
              bottom: 6,
              child: SharedLabel(weight: FontWeight.w400),
            ),
          ],
        ],
      ),
    );
  }
}

/// "Shared", white, at the foot of a photo or a milestone.
class SharedLabel extends StatelessWidget {
  const SharedLabel({super.key, this.weight = FontWeight.w700});

  final FontWeight weight;

  @override
  Widget build(BuildContext context) {
    return Text(
      kSharedLabel,
      key: kSharedLabelKey,
      style: TextStyle(
        fontSize: 12,
        fontWeight: weight,
        color: const Color(0xFFFFFFFF),
        shadows: kTextShadows,
      ),
    );
  }
}

const Key kSharedLabelKey = ValueKey('work-shared');

class _MilestoneBlock extends StatelessWidget {
  const _MilestoneBlock({required this.milestone, required this.data});

  final WorkMilestone milestone;
  final WorkData data;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final shared = milestoneShare(milestone, data.posts) != WorkShare.none;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: kWorkGutter),
      child: GestureDetector(
        key: ValueKey('work-milestone-${milestone.key}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => showWorkMilestone(context, milestone),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox.square(
              dimension: kWorkMilestoneSize,
              child: WorkMilestoneSquare(milestone: milestone, shared: shared),
            ),
            const SizedBox(height: kWorkMilestoneTextGap),
            Text(
              milestoneTitle(milestone),
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: tokens.textPrimary,
              ),
            ),
            Text(
              milestoneLine(milestone),
              style: theme.textTheme.labelMedium?.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: tokens.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A milestone's square: its cover as it was posted — the collage alone,
/// as the post carried it — or, never posted, its photos' collage, or its
/// one photo; under a light scrim, a white ring with the hours, and
/// "Shared" when it was.
class WorkMilestoneSquare extends StatelessWidget {
  const WorkMilestoneSquare({super.key, required this.milestone, required this.shared});

  final WorkMilestone milestone;
  final bool shared;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final thumb = milestone.collage?.thumbUrl;
    final Widget cover;
    if (thumb != null && thumb.isNotEmpty) {
      cover = SondrPhoto(
        key: kWorkCoverPostedKey,
        url: thumb,
        placeholder: (_) => ColoredBox(color: tokens.ringTrack),
        error: (_) => ColoredBox(color: tokens.ringTrack),
      );
    } else if (milestone.photos.length > 1) {
      cover = MilestoneCollage(
        key: kWorkCoverCollageKey,
        photos: [for (final p in milestone.photos) cachedPhotoProvider(p.photoUrl)],
        size: const Size.square(kWorkMilestoneSize),
      );
    } else if (milestone.photos.length == 1) {
      cover = SondrPhoto(
        key: kWorkCoverSingleKey,
        url: milestone.photos.single.photoUrl,
        placeholder: (_) => ColoredBox(color: tokens.ringTrack),
        error: (_) => ColoredBox(color: tokens.ringTrack),
      );
    } else {
      cover = ColoredBox(key: kWorkCoverNoneKey, color: tokens.surface);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(kWorkRadius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          cover,
          const IgnorePointer(child: ColoredBox(color: Color(0x40000000))),
          Center(child: WorkMilestoneRing(hours: milestone.hours)),
          if (shared) const Positioned(left: 10, bottom: 8, child: SharedLabel()),
        ],
      ),
    );
  }
}

const Key kWorkCoverPostedKey = ValueKey('work-cover-posted');
const Key kWorkCoverCollageKey = ValueKey('work-cover-collage');
const Key kWorkCoverSingleKey = ValueKey('work-cover-single');
const Key kWorkCoverNoneKey = ValueKey('work-cover-none');

/// A finished milestone's ring on its square: white, Ø56, 4 thick, the
/// hours inside.
class WorkMilestoneRing extends StatelessWidget {
  const WorkMilestoneRing({super.key, required this.hours});

  final int hours;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: kWorkRingSize,
      child: CustomPaint(
        painter: const _RingPainter(),
        child: Center(
          child: Text(
            '${hours}h',
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: Color(0xFFFFFFFF),
              shadows: kTextShadows,
            ),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawCircle(
      size.center(Offset.zero),
      (size.width - kWorkRingStroke) / 2,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = kWorkRingStroke
        ..color = const Color(0xFFFFFFFF),
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) => false;
}
