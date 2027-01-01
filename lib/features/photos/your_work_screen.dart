import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/greyscale_tokens.dart';
import '../../core/utils/date.dart';
import '../../core/backend.dart';
import '../../shared/cached_photo.dart';
import '../../shared/hold_to_delete.dart';
import '../feed/collage_layout.dart' show PhotoFraming;
import '../feed/widgets/milestone_cover.dart';
import '../feed/widgets/post_chrome.dart' show kTextShadows, postImageProvider;
import '../history/calendar_filter.dart';
import '../tasks/models/task.dart';
import '../tasks/tasks_providers.dart';
import 'delete_photo.dart';
import 'models/photo.dart';
import 'work_viewer.dart';
import 'your_work.dart';

/// "Your work": every photo, every milestone and every task finished, as
/// one story, newest first, by month — and, from build 123, the body of
/// Profile rather than a page of its own.
///
/// One grid: three across, 3:4, every tile the same size. A milestone or a
/// finished task is a tile like a photo is — its collage under a white ring
/// — where it happened among the photos. The control above it is the
/// calendar's, here choosing one task; the choice is [workFilterProvider],
/// so anything that used to open the page with a task chosen sets it and
/// goes to Profile.

const double kWorkGutter = 24;
const double kWorkTileGap = 8;
const double kWorkRadius = 13;
const int kWorkColumns = 3;

/// A tile is 3:4, whatever it holds.
const double kWorkTileAspect = 3 / 4;

/// The width a tile was drawn at (three across a 390 screen). What sits
/// ON a moment's tile — the ring, its figure, the two lines — is sized as
/// a share of the tile, so it is the same picture on every phone.
const double kWorkTileDesignWidth = (390 - 2 * kWorkGutter - 2 * kWorkTileGap) / 3;
const double kWorkRingSize = 44;
const double kWorkRingStroke = 3.5;

/// Under a month's line, before its tiles; and after its last tile,
/// before the next month's line.
const double kWorkHeadingGap = 10;
const double kWorkMonthGap = 28;

/// What a finished task's tile says under its name.
const String kWorkFinishedLine = 'Finished';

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

/// The task the story is narrowed to, or null for all of them.
///
/// Held here rather than on a page: the story is part of Profile now, and
/// a way in that used to open "Your work" with a task chosen sets this and
/// shows Profile. A new account starts with none.
class WorkFilter extends Notifier<String?> {
  @override
  String? build() {
    ref.watch(currentUidProvider);
    return null;
  }

  void set(String? taskId) => state = taskId;
}

final workFilterProvider = NotifierProvider<WorkFilter, String?>(WorkFilter.new);

/// The months to draw: everything in [data], narrowed to the chosen task
/// when it still exists.
({List<WorkMonth> months, Task? task}) workStory(
  WorkData data,
  List<Task> tasks,
  String? chosen,
) {
  final task = chosen == null
      ? null
      : tasks.where((t) => t.id == chosen).firstOrNull;
  return (
    // A task that has gone is no choice at all.
    months: workMonths(
      photos: data.photos,
      milestones: data.milestones,
      finished: data.finished,
      tasks: tasks,
      taskId: task?.id,
    ),
    task: task,
  );
}

/// The control above the story: "All tasks", or the chosen task's name.
/// The calendar's own, with its right edge on the page's gutter.
class WorkFilterBar extends ConsumerWidget {
  const WorkFilterBar({super.key, required this.gutter});

  final double gutter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = ref.watch(tasksProvider).value ?? const <Task>[];
    final chosen = ref.watch(workFilterProvider);
    final task = chosen == null
        ? null
        : tasks.where((t) => t.id == chosen).firstOrNull;
    return Padding(
      padding: EdgeInsets.only(
        right: math.max(0, gutter - kCalendarControlInset),
      ),
      child: Align(
        alignment: Alignment.centerRight,
        child: CalendarFilterControl(
          name: task?.name,
          onTap: () => showTaskChoiceSheet(
            context,
            ref,
            title: kWorkChooseTitle,
            current: task?.id,
            onChanged: (id) => ref.read(workFilterProvider.notifier).set(id),
          ),
        ),
      ),
    );
  }
}

const Key kWorkListKey = ValueKey('work-list');
const Key kWorkEmptyKey = ValueKey('work-empty');

/// The story itself, as slivers for the page that holds it: the control,
/// then the months — or the one line that says there is nothing yet.
/// Nothing is drawn under the control until the story's data is in.
class WorkStory extends ConsumerWidget {
  const WorkStory({super.key, required this.gutter});

  /// The page's horizontal margin.
  final double gutter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = ref.watch(tasksProvider).value ?? const <Task>[];
    final data = ref.watch(workDataProvider);
    final story = data.value == null
        ? null
        : workStory(data.value!, tasks, ref.watch(workFilterProvider));
    final months = story?.months ?? const <WorkMonth>[];
    final inView = [for (final m in months) ...m.photos];
    return SliverMainAxisGroup(
      slivers: [
        // The control is its own 44 of tap, so its words sit 14 under
        // whatever rule the page draws above it.
        SliverToBoxAdapter(child: WorkFilterBar(gutter: gutter)),
        if (data.hasValue && months.isEmpty)
          SliverToBoxAdapter(child: WorkEmpty(gutter: gutter))
        else if (data.hasValue)
          SliverList.builder(
            key: kWorkListKey,
            itemCount: months.length,
            itemBuilder: (context, i) => WorkMonthBlock(
              month: months[i],
              data: data.value!,
              inView: inView,
              gutter: gutter,
              last: i == months.length - 1,
            ),
          ),
      ],
    );
  }
}

/// What stands where the story would, with nothing in it yet.
class WorkEmpty extends StatelessWidget {
  const WorkEmpty({super.key, required this.gutter});

  final double gutter;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: Text(
        kWorkEmpty,
        key: kWorkEmptyKey,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          fontSize: 13,
          color: tokens.textSecondary,
        ),
      ),
    );
  }
}

/// A month's line: its name at the left, what it holds at the right.
class WorkMonthLine extends StatelessWidget {
  const WorkMonthLine({
    super.key,
    required this.month,
    required this.summary,
    required this.gutter,
  });

  final DateTime month;
  final String summary;
  final double gutter;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            '${DayKey.monthName(month.month)} ${month.year}',
            style: theme.textTheme.bodyMedium?.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              summary,
              key: ValueKey('work-summary-${month.year}-${month.month}'),
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w400,
                color: tokens.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Tiles, three across, every one the same size: 3:4.
class WorkTileGrid extends StatelessWidget {
  const WorkTileGrid({super.key, required this.gutter, required this.tiles});

  final double gutter;
  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: LayoutBuilder(
        builder: (context, c) {
          // Floored to a hundredth, so three and their gaps can never
          // measure a hair over the row and wrap the third.
          final w = ((c.maxWidth - (kWorkColumns - 1) * kWorkTileGap) /
                      kWorkColumns *
                      100)
                  .floorToDouble() /
              100;
          return Wrap(
            spacing: kWorkTileGap,
            runSpacing: kWorkTileGap,
            children: [
              for (final t in tiles)
                SizedBox(width: w, height: w / kWorkTileAspect, child: t),
            ],
          );
        },
      ),
    );
  }
}

/// One month of my story: its line, then its tiles in one grid — photos,
/// milestones and finished tasks where they happened.
class WorkMonthBlock extends ConsumerWidget {
  const WorkMonthBlock({
    super.key,
    required this.month,
    required this.data,
    required this.inView,
    required this.gutter,
    required this.last,
  });

  final WorkMonth month;
  final WorkData data;

  /// Every photo in view, across the months: what a photo's viewer pages
  /// through.
  final List<Photo> inView;
  final double gutter;
  final bool last;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : kWorkMonthGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WorkMonthLine(month: month.month, summary: month.summary, gutter: gutter),
          const SizedBox(height: kWorkHeadingGap),
          WorkTileGrid(
            gutter: gutter,
            tiles: [
              for (final item in month.items)
                switch (item) {
                  WorkPhotoItem(:final photo) => HoldToAsk(
                    onHold: () => askToDeleteWorkPhoto(context, ref, photo),
                    child: GestureDetector(
                      key: ValueKey('work-photo-${photo.id}'),
                      onTap: () => showWorkPhotos(
                        context,
                        photos: inView,
                        index: math.max(0, inView.indexWhere((x) => x.id == photo.id)),
                      ),
                      child: WorkPhotoTile(
                        photo: photo,
                        shared: photoShare(photo, data.posts) != WorkShare.none,
                      ),
                    ),
                  ),
                  WorkMilestoneItem(:final milestone) => GestureDetector(
                    key: ValueKey('work-milestone-${milestone.key}'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => showWorkMilestone(context, milestone),
                    child: WorkMomentTile(
                      photoUrls: [for (final p in milestone.photos) p.photoUrl],
                      thumbUrl: milestone.collage?.thumbUrl,
                      ring: '${milestone.hours}h',
                      name: milestone.task.name,
                      line: workHoursLine(milestone.hours),
                    ),
                  ),
                  WorkFinishedItem(:final finished) => GestureDetector(
                    key: ValueKey('work-finished-${finished.taskId}'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => showWorkFinished(context, finished),
                    child: WorkMomentTile(
                      photoUrls: [for (final p in finished.photos) p.photoUrl],
                      thumbUrl: finished.collage.thumbUrl,
                      ring: finished.totalSeconds == null
                          ? null
                          : finishedRingLabel(finished.totalSeconds!),
                      name: finished.taskName,
                      line: kWorkFinishedLine,
                    ),
                  ),
                },
            ],
          ),
        ],
      ),
    );
  }
}

/// "20 hours"; "1 hour" is never a milestone, but a figure is a figure.
String workHoursLine(int hours) => hours == 1 ? '1 hour' : '$hours hours';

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

/// A moment's tile — a milestone reached, a task finished: its collage
/// under a scrim, a white ring with the hours, then its task's name and
/// what happened. The same size as a photo's tile.
///
/// The picture is the moment's photos as a collage, or its one photo; with
/// none left, the cover it was posted with; with nothing at all, the plain
/// surface — the ring and the words still stand.
class WorkMomentTile extends StatelessWidget {
  const WorkMomentTile({
    super.key,
    required this.photoUrls,
    required this.name,
    required this.line,
    this.ring,
    this.thumbUrl,
    this.framings,
  });

  final List<String> photoUrls;
  final List<PhotoFraming>? framings;
  final String? thumbUrl;

  /// What the ring says — "40h" — or null for a ring with nothing in it.
  final String? ring;
  final String name;
  final String line;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(kWorkRadius),
      child: LayoutBuilder(
        builder: (context, c) {
          final size = c.biggest;
          final k = size.width / kWorkTileDesignWidth;
          final thumb = thumbUrl;
          final Widget cover;
          if (photoUrls.length > 1) {
            cover = MilestoneCollage(
              key: kWorkCoverCollageKey,
              photos: [for (final u in photoUrls) postImageProvider(u)],
              framings: framings,
              size: size,
              gap: 2,
            );
          } else if (photoUrls.length == 1) {
            cover = SondrPhoto(
              key: kWorkCoverSingleKey,
              url: photoUrls.single,
              placeholder: (_) => ColoredBox(color: tokens.ringTrack),
              error: (_) => ColoredBox(color: tokens.ringTrack),
            );
          } else if (thumb != null && thumb.isNotEmpty) {
            cover = SondrPhoto(
              key: kWorkCoverPostedKey,
              url: thumb,
              placeholder: (_) => ColoredBox(color: tokens.ringTrack),
              error: (_) => ColoredBox(color: tokens.ringTrack),
            );
          } else {
            cover = ColoredBox(key: kWorkCoverNoneKey, color: tokens.surface);
          }
          const white = Color(0xFFFFFFFF);
          return Stack(
            fit: StackFit.expand,
            children: [
              cover,
              const IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [0, 0.6, 1],
                      colors: [
                        Color(0x40000000),
                        Color(0x59000000),
                        Color(0xB3000000),
                      ],
                    ),
                  ),
                ),
              ),
              // The ring's centre at two fifths of the way down, clear of
              // the two lines at the foot.
              Positioned(
                left: 0,
                right: 0,
                top: size.height * 0.4 - kWorkRingSize * k / 2,
                child: Center(
                  child: WorkTileRing(label: ring, size: kWorkRingSize * k),
                ),
              ),
              Positioned(
                left: 8 * k,
                right: 8 * k,
                bottom: 7 * k,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (name.isNotEmpty)
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12 * k,
                          fontWeight: FontWeight.w700,
                          color: white,
                          shadows: kTextShadows,
                        ),
                      ),
                    Text(
                      line,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11 * k,
                        fontWeight: FontWeight.w400,
                        color: white,
                        shadows: kTextShadows,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

const Key kWorkCoverPostedKey = ValueKey('work-cover-posted');
const Key kWorkCoverCollageKey = ValueKey('work-cover-collage');
const Key kWorkCoverSingleKey = ValueKey('work-cover-single');
const Key kWorkCoverNoneKey = ValueKey('work-cover-none');
const Key kWorkRingKey = ValueKey('work-ring');

/// The ring on a moment's tile: white, whole, its figure inside. White is
/// a thing done — a milestone reached, a task finished — never progress.
class WorkTileRing extends StatelessWidget {
  const WorkTileRing({super.key, required this.label, required this.size});

  final String? label;
  final double size;

  @override
  Widget build(BuildContext context) {
    final k = size / kWorkRingSize;
    final label = this.label;
    return SizedBox.square(
      key: kWorkRingKey,
      dimension: size,
      child: CustomPaint(
        painter: _RingPainter(kWorkRingStroke * k),
        child: Center(
          child: label == null
              ? null
              : Padding(
                  padding: EdgeInsets.symmetric(horizontal: 5 * k),
                  // A figure wider than the ring ("120h" at the largest
                  // text) is drawn smaller, never cut.
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 11 * k,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFFFFFFFF),
                        shadows: kTextShadows,
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.stroke);

  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawCircle(
      size.center(Offset.zero),
      (size.width - stroke) / 2,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = const Color(0xFFFFFFFF),
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.stroke != stroke;
}
