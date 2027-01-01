import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/greyscale_tokens.dart';
import '../../core/utils/date.dart';
import '../../core/utils/duration_format.dart';
import '../../core/utils/figma_scale.dart';
import '../../shared/blur_sheet.dart';
import '../habits/habits_providers.dart';
import '../habits/models/daily_habits.dart';
import '../photos/models/photo.dart';
import '../tasks/finished.dart';
import '../tasks/models/task.dart';
import '../tasks/tasks_providers.dart';

/// What the calendar shows: every task, or one task's days, or one habit's.
///
/// Held by the screen that shows it, not by a provider, so leaving the
/// screen is what resets it.

/// A slice or an inner ring the filter picks out.
const Color kCalendarFilterFill = Color(0xFFADADAD);

/// A day the filter does not pick out, and a day still to come.
const double kCalendarDimmed = 0.28;

/// Every change of filter fades over this.
const Duration kCalendarFilterFade = Duration(milliseconds: 250);

/// The control's right inset, and its least tap height.
const double kCalendarControlInset = 16;
const double kCalendarControlTap = 44;

enum CalendarFilterKind { task, habit }

@immutable
class CalendarFilter {
  const CalendarFilter.task(this.id) : kind = CalendarFilterKind.task;
  const CalendarFilter.habit(this.id) : kind = CalendarFilterKind.habit;

  final CalendarFilterKind kind;
  final String id;

  bool get isTask => kind == CalendarFilterKind.task;

  @override
  bool operator ==(Object other) =>
      other is CalendarFilter && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);
}

/// The name the control shows for [filter], or null when the task or habit
/// is gone — which the control reads as no filter at all.
String? filterName(
  CalendarFilter? filter,
  List<Task> tasks,
  HabitsState? habits,
) {
  if (filter == null) return null;
  if (filter.isTask) {
    return tasks.where((t) => t.id == filter.id).firstOrNull?.name;
  }
  return habits?.liveList.where((h) => h.id == filter.id).firstOrNull?.name;
}

/// Whether [filter] picks out the day [key]: the task has time on it, or
/// the habit was done.
bool filterPicksDay(
  CalendarFilter filter,
  String key,
  List<Task> tasks,
  HabitsState? habits,
) {
  if (filter.isTask) {
    final task = tasks.where((t) => t.id == filter.id).firstOrNull;
    return (task?.secondsByDay[key] ?? 0) > 0;
  }
  return habitDoneOn(habits?.days[key], filter.id);
}

bool habitDoneOn(DailyHabits? day, String habitId) =>
    day?.ticks.any((t) => t.habitId == habitId && t.done) ?? false;

/// The photos a filtered cell may show: under a task, that task's alone;
/// under a habit, none.
List<Photo> filterPhotos(CalendarFilter? filter, List<Photo> photos) {
  if (filter == null) return photos;
  if (!filter.isTask) return const [];
  return [
    for (final p in photos)
      if (p.taskId == filter.id) p,
  ];
}

/// The line at the right of a month's title: "Golf · 4 days · 6h 20m", or
/// "Read · 1 day". Null with no filter, and for a month with no days.
String? monthSummary(
  CalendarFilter? filter,
  DateTime month,
  List<Task> tasks,
  HabitsState? habits,
) {
  final name = filterName(filter, tasks, habits);
  if (filter == null || name == null) return null;
  final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
  var days = 0;
  var seconds = 0;
  final task = filter.isTask
      ? tasks.where((t) => t.id == filter.id).firstOrNull
      : null;
  for (var d = 1; d <= daysInMonth; d++) {
    final key = DayKey.of(DateTime(month.year, month.month, d));
    if (filter.isTask) {
      final s = task?.secondsByDay[key] ?? 0;
      if (s > 0) {
        days++;
        seconds += s;
      }
    } else if (habitDoneOn(habits?.days[key], filter.id)) {
      days++;
    }
  }
  if (days == 0) return null;
  final count = days == 1 ? '1 day' : '$days days';
  if (!filter.isTask) return '$name · $count';
  return '$name · $count · ${DurationFormat.hm(Duration(seconds: seconds))}';
}

/// The control at the right of the back chevron's row: "All tasks", quiet,
/// with no filter; the chosen name, bold and white, with one.
class CalendarFilterControl extends StatelessWidget {
  const CalendarFilterControl({
    super.key,
    required this.name,
    required this.onTap,
    this.allLabel = 'All tasks',
  });

  /// The chosen task or habit, or null for none.
  final String? name;
  final VoidCallback onTap;
  final String allLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final label = name ?? allLabel;
    final style = theme.textTheme.bodyMedium?.copyWith(
      fontSize: 13,
      fontWeight: name == null ? FontWeight.w400 : FontWeight.w700,
      color: name == null ? tokens.textSecondary : tokens.textPrimary,
    );
    return GestureDetector(
      key: kCalendarControlKey,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: kCalendarControlTap,
          minWidth: kCalendarControlTap,
          maxWidth: width * 0.5,
        ),
        child: Padding(
          padding: const EdgeInsets.only(
            left: 8,
            right: kCalendarControlInset,
          ),
          child: Align(
            alignment: Alignment.centerRight,
            widthFactor: 1,
            child: AnimatedSwitcher(
              duration: kCalendarFilterFade,
              child: Text(
                label,
                key: ValueKey(label),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const Key kCalendarControlKey = ValueKey('calendar-filter-control');

/// The picker: "Show on the calendar", Tasks and Habits under the title.
/// Tapping an item applies it and closes; tapping the current one clears
/// the filter and closes. [onChanged] hears the new filter, null for none.
Future<void> showCalendarFilterSheet(
  BuildContext context,
  WidgetRef ref, {
  required CalendarFilter? current,
  required ValueChanged<CalendarFilter?> onChanged,
}) {
  final active = ref.read(activeTasksProvider);
  final finished = ref.read(finishedTasksProvider);
  final archived = ref.read(archivedTasksProvider);
  final habits = ref.read(habitsProvider).value?.liveList ?? const [];

  BlurView view(BlurSheetHandle handle, CalendarFilterKind tab) {
    BlurItem item(
      CalendarFilter f,
      String name, {
      bool quiet = false,
      String? finishedTotal,
    }) {
      final chosen = f == current;
      return BlurItem(
        label: name,
        quiet: quiet,
        secondary: finishedTotal != null,
        detail: finishedTotal == null ? null : '· $finishedTotal',
        weight: chosen ? FontWeight.w700 : FontWeight.w400,
        onTap: () {
          onChanged(chosen ? null : f);
          handle.close();
        },
      );
    }

    final items = tab == CalendarFilterKind.task
        ? [
            for (final t in active) item(CalendarFilter.task(t.id), t.name),
            // Finished: after the active ones, newest finished first,
            // lighter, with their time.
            for (final t in finished)
              item(
                CalendarFilter.task(t.id),
                t.name,
                finishedTotal: formatFinishedTotal(t.totalSeconds),
              ),
            for (final t in archived)
              item(CalendarFilter.task(t.id), t.name, quiet: true),
          ]
        : [for (final h in habits) item(CalendarFilter.habit(h.id), h.name)];

    return BlurView(
      title: 'Show on the calendar',
      pinned: (context, titleBottom) => FilterPickerBody(
        titleBottom: titleBottom,
        tabs: [
          (
            label: 'Tasks',
            open: tab == CalendarFilterKind.task,
            onTap: () =>
                handle.update(view(handle, CalendarFilterKind.task)),
          ),
          (
            label: 'Habits',
            open: tab == CalendarFilterKind.habit,
            onTap: () =>
                handle.update(view(handle, CalendarFilterKind.habit)),
          ),
        ],
        items: items,
      ),
    );
  }

  return showBlurSheet(
    context,
    (handle) => view(handle, current?.kind ?? CalendarFilterKind.task),
  );
}

typedef FilterTab = ({String label, bool open, VoidCallback onTap});

/// Under a picker's title: its tabs, if it has any, then its items,
/// centred in what is left above the exit as every blur list is.
class FilterPickerBody extends StatelessWidget {
  const FilterPickerBody({
    super.key,
    required this.titleBottom,
    required this.items,
    this.tabs = const [],
  });

  final double titleBottom;
  final List<FilterTab> tabs;
  final List<BlurItem> items;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);
    final tabStyle = theme.textTheme.labelLarge?.copyWith(
      fontWeight: FontWeight.w700,
    );
    final screen = MediaQuery.sizeOf(context).height;
    return Padding(
      padding: EdgeInsets.only(
        top: titleBottom + kBlurExplanationGap * scale,
        bottom: (screen - kBlurListBottom * scale).clamp(0, screen),
        left: kBlurSideInset * scale,
        right: kBlurSideInset * scale,
      ),
      child: Column(
        children: [
          if (tabs.isNotEmpty)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (final t in tabs)
                  GestureDetector(
                    key: ValueKey('filter-tab-${t.label}'),
                    behavior: HitTestBehavior.opaque,
                    onTap: t.onTap,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: kBlurTapMinHeight,
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: kBlurItemPad * scale,
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            t.label,
                            style: tabStyle?.copyWith(
                              color: t.open
                                  ? tokens.textPrimary
                                  : tokens.textTertiary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final item in items)
                      BlurAnswer(item: item, scale: scale),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A picker of tasks alone — Profile's "All tasks": active tasks, then the
/// finished (newest first, lighter, with their time), then archived in
/// grey, the current one bold. Tapping one applies it and
/// closes; tapping the current one clears it and closes. [onChanged] hears
/// the task's id, null for none.
Future<void> showTaskChoiceSheet(
  BuildContext context,
  WidgetRef ref, {
  required String title,
  required String? current,
  required ValueChanged<String?> onChanged,
}) {
  final active = ref.read(activeTasksProvider);
  final finished = ref.read(finishedTasksProvider);
  final archived = ref.read(archivedTasksProvider);
  return showBlurSheet(context, (handle) {
    BlurItem item(Task t, {bool quiet = false, bool done = false}) {
      final chosen = t.id == current;
      return BlurItem(
        label: t.name,
        quiet: quiet,
        secondary: done,
        detail: done ? '· ${formatFinishedTotal(t.totalSeconds)}' : null,
        weight: chosen ? FontWeight.w700 : FontWeight.w400,
        onTap: () {
          onChanged(chosen ? null : t.id);
          handle.close();
        },
      );
    }

    final items = [
      for (final t in active) item(t),
      for (final t in finished) item(t, done: true),
      for (final t in archived) item(t, quiet: true),
    ];
    return BlurView(
      title: title,
      pinned: (context, titleBottom) =>
          FilterPickerBody(titleBottom: titleBottom, items: items),
    );
  });
}
