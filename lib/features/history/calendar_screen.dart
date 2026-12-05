import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/date.dart';
import '../habits/habits_providers.dart';
import '../habits/models/daily_habits.dart';
import '../photos/models/photo.dart';
import '../photos/photos_repository.dart';
import '../tasks/models/task.dart';
import '../tasks/tasks_providers.dart';
import '../../core/theme/greyscale_tokens.dart';
import 'calendar_filter.dart';
import 'day_detail_sheet.dart';
import 'day_ring.dart';

/// Calendar history: a vertically scrolling list of months. The current month
/// is pinned at the top (it's the newest — there are no future months above it)
/// and scrolling down reveals progressively older months, stopping at the
/// earliest month that has any recorded data. Each day is a segmented mini ring
/// of that day's task split + habits; tap a day for its detail. Future days in
/// the current month are dimmed and inert.
///
/// The control at the top right narrows it to one task's days or one
/// habit's. The filter lives here, so leaving the calendar resets it.
class CalendarScreen extends ConsumerStatefulWidget {
  const CalendarScreen({super.key});

  @override
  ConsumerState<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends ConsumerState<CalendarScreen> {
  CalendarFilter? _filter;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = GreyscaleTokens.of(context);
    final tasks = ref.watch(tasksProvider).value ?? const <Task>[];
    final habits = ref.watch(habitsProvider).value;

    final months = _monthsToShow(tasks, habits);
    final name = filterName(_filter, tasks, habits);
    // A task or habit that has gone is no filter at all.
    final filter = name == null ? null : _filter;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        toolbarHeight: 52,
        iconTheme: const IconThemeData(size: 20),
        // Explicit left-aligned back chevron, visually flush with the grid
        // content edge / month label (x=12). Left pad 10 accounts for the
        // glyph's internal whitespace so the visible arrow sits under the "J".
        leadingWidth: 44, // 22 pad + 20 icon + 2 slack
        leading: IconButton(
          padding: const EdgeInsets.only(left: 22),
          alignment: Alignment.centerLeft,
          constraints: const BoxConstraints(),
          icon: const Icon(Icons.arrow_back_ios_new, size: 20),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        actions: [
          CalendarFilterControl(
            name: name,
            onTap: () => showCalendarFilterSheet(
              context,
              ref,
              current: filter,
              onChanged: (f) {
                if (mounted) setState(() => _filter = f);
              },
            ),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        // Tighter horizontal inset so the 7-column grid fits the larger circles.
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 32),
          itemCount: months.length,
          itemBuilder: (context, i) {
            final month = months[i];
            return Padding(
              padding: const EdgeInsets.only(bottom: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Month label: left-aligned flush with the grid content edge
                  // (x=12 via the ListView inset), Bold 20.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 8, 0, 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text(
                          '${DayKey.monthName(month.month)} ${month.year}',
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 12),
                        // The summary, right, on the title's baseline. The
                        // list's inset is 12; 4 more puts it at 16.
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: AnimatedSwitcher(
                              duration: kCalendarFilterFade,
                              layoutBuilder: (current, previous) => Stack(
                                alignment: Alignment.centerRight,
                                children: [...previous, ?current],
                              ),
                              child: _summary(
                                monthSummary(filter, month, tasks, habits),
                                theme,
                                tokens,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _MonthGrid(
                    month: month,
                    tasks: tasks,
                    habits: habits,
                    filter: filter,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _summary(String? text, ThemeData theme, GreyscaleTokens tokens) {
    // Kept as a line even when empty, so nothing moves when one appears.
    return Text(
      text ?? '',
      key: ValueKey('month-summary-${text ?? ''}'),
      textAlign: TextAlign.right,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.labelMedium?.copyWith(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: tokens.textSecondary,
      ),
    );
  }

  /// Months to show, newest first: the current month down to the earliest month
  /// with any recorded data (task time or a habit record). Falls back to just
  /// the current month when there's no data yet.
  List<DateTime> _monthsToShow(List<Task> tasks, HabitsState? habits) {
    final now = DateTime.now();
    final current = DateTime(now.year, now.month);

    String? earliestKey;
    void consider(String key) {
      if (earliestKey == null || key.compareTo(earliestKey!) < 0) {
        earliestKey = key;
      }
    }

    for (final t in tasks) {
      t.secondsByDay.keys.forEach(consider);
    }
    if (habits != null) {
      habits.days.keys.forEach(consider);
    }

    final DateTime earliest;
    if (earliestKey == null) {
      earliest = current;
    } else {
      final d = DayKey.parse(earliestKey!);
      earliest = DateTime(d.year, d.month);
    }

    final months = <DateTime>[];
    var m = current;
    while (!m.isBefore(earliest)) {
      months.add(m);
      m = DateTime(m.year, m.month - 1);
    }
    return months;
  }
}

/// One month's grid. Non-scrolling — it lives inside the outer month scroll.
/// Watches its own month's photos so each cell can show that day's first capture
/// inside the effort ring. Rings render immediately from tasks/habits; the photos
/// fill in when the month query resolves (no layout shift — the fill sits in a
/// fixed-size slot inside the ring).
class _MonthGrid extends ConsumerWidget {
  const _MonthGrid({
    required this.month,
    required this.tasks,
    required this.habits,
    this.filter,
  });

  final DateTime month;
  final List<Task> tasks;
  final HabitsState? habits;
  final CalendarFilter? filter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = DateTime.now();
    final todayDate = DateTime(now.year, now.month, now.day);
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;

    final monthKey = DayKey.monthPrefix(month);
    final byDay =
        ref.watch(photosForMonthProvider(monthKey)).value ??
        const <String, List<Photo>>{};

    // Sequential 7-across grid starting at day 1 (no weekday alignment).
    final cells = <Widget>[];
    for (var day = 1; day <= daysInMonth; day++) {
      final date = DateTime(month.year, month.month, day);
      final key = DayKey.of(date);
      final isFuture = date.isAfter(todayDate);
      final isToday = date == todayDate;
      final segments = <double>[
        for (final t in tasks) (t.secondsByDay[key] ?? 0).toDouble(),
      ];
      // That day's habits as per-habit done/not-done segments, like the dial.
      final habitStates = <bool>[
        for (final tick in habits?.days[key]?.ticks ?? const []) tick.done,
      ];

      final dayPhotos = byDay[key] ?? const <Photo>[];
      final f = filter;
      final picked = f != null && filterPicksDay(f, key, tasks, habits);
      final taskIndex = f != null && f.isTask
          ? tasks.indexWhere((t) => t.id == f.id)
          : -1;
      final habitDone = f != null && !f.isTask && picked;
      final tokens = GreyscaleTokens.of(context);
      final dial = CalendarDayRing(
        key: ValueKey('calendar-ring-$key'),
        size: 49,
        day: day,
        isToday: isToday,
        segments: segments,
        habitStates: habitStates,
        photos: filterPhotos(f, dayPhotos),
        onlyTaskIndex: f != null && f.isTask ? taskIndex : null,
        onlyColor: kCalendarFilterFill,
        // A task filter leaves the habits as the empty track; a habit
        // filter leaves the tasks so, and fills the habits on a day the
        // habit was done.
        innerSolid: f == null
            ? null
            : (habitDone ? kCalendarFilterFill : kDialEmpty),
        outerSolid: f != null && !f.isTask ? kDialEmpty : null,
        dateColor: picked ? tokens.textPrimary : null,
      );

      final dimmed = isFuture || (f != null && !picked);
      cells.add(
        AnimatedOpacity(
          key: ValueKey('calendar-cell-$key'),
          duration: kCalendarFilterFade,
          opacity: dimmed ? kCalendarDimmed : 1,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: isFuture
                ? null
                : () => showDayDetailSheet(
                    context,
                    key,
                    focusTaskId: f != null && f.isTask ? f.id : null,
                  ),
            child: Center(
              child: AnimatedSwitcher(
                duration: kCalendarFilterFade,
                child: KeyedSubtree(
                  key: ValueKey(f),
                  child: dial,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return GridView.count(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      crossAxisCount: 7,
      mainAxisSpacing: 8,
      crossAxisSpacing: 4,
      children: cells,
    );
  }
}
