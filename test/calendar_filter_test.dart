import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/core/utils/date.dart';
import 'package:sondr/features/habits/habits_providers.dart';
import 'package:sondr/features/habits/models/daily_habits.dart';
import 'package:sondr/features/habits/models/habit.dart';
import 'package:sondr/features/history/calendar_filter.dart';
import 'package:sondr/features/history/calendar_screen.dart';
import 'package:sondr/features/history/day_detail_sheet.dart';
import 'package:sondr/features/history/day_ring.dart';
import 'package:sondr/features/history/history_providers.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/photos/photos_repository.dart';
import 'package:sondr/features/profile/profile_providers.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/shared/blur_sheet.dart';
import 'package:sondr/shared/cached_photo.dart';
import 'package:sondr/shared/ring/segmented_dial.dart';

import 'tiny_png.dart';

/// The calendar, narrowed to one task's days or one habit's.
void main() {
  // Last month: always wholly in the past, whatever day the suite runs.
  final now = DateTime.now();
  final month = DateTime(now.year, now.month - 1);
  String key(int day) => DayKey.of(DateTime(month.year, month.month, day));

  // Golf: the 2nd (1h) and 3rd (30m). Piano: the 2nd (20m). Chess,
  // archived: the 4th (2h). Read was done on the 3rd only.
  List<Task> tasks() => [
    Task(id: 'golf', name: 'Golf', secondsByDay: {key(2): 3600, key(3): 1800}),
    Task(id: 'piano', name: 'Piano', secondsByDay: {key(2): 1200}),
    Task(id: 'chess', name: 'Chess', archived: true, secondsByDay: {key(4): 7200}),
  ];
  HabitsState habits() => HabitsState(
    liveList: const [Habit(id: 'read', name: 'Read'), Habit(id: 'walk', name: 'Walk')],
    days: {
      key(2): DailyHabits(dayKey: key(2), ticks: const [
        HabitTick(habitId: 'read', name: 'Read', done: false),
        HabitTick(habitId: 'walk', name: 'Walk', done: true),
      ]),
      key(3): DailyHabits(dayKey: key(3), ticks: const [
        HabitTick(habitId: 'read', name: 'Read', done: true),
        HabitTick(habitId: 'walk', name: 'Walk', done: false),
      ]),
    },
  );

  Photo photo(String task, int day, int ts) => Photo(
    taskId: task,
    taskName: task,
    dayKey: key(day),
    timestamp: ts,
    sessionSeconds: 60,
    photoUrl: 'https://x/$task-$ts.jpg',
    storagePath: '',
    cumulativeSeconds: ts,
  );
  // The 2nd: Piano's photo first, then Golf's.
  final photos = {
    key(2): [photo('piano', 2, 1), photo('golf', 2, 2)],
  };

  setUp(() {
    final before = photoImageProviderFactory;
    photoImageProviderFactory = (_) => MemoryImage(tinyPng);
    addTearDown(() => photoImageProviderFactory = before);
  });

  Future<void> open(WidgetTester tester, {double textScale = 1.0, bool viaButton = false}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          tasksProvider.overrideWith(() => _StubTasks(tasks())),
          habitsProvider.overrideWith(() => _StubHabits(habits())),
          photosForMonthProvider.overrideWith((ref, m) async => photos),
          photosForDayProvider.overrideWith((ref, d) async => photos[d] ?? const []),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: viaButton
              ? Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: TextButton(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => const CalendarScreen()),
                        ),
                        child: const Text('calendar'),
                      ),
                    ),
                  ),
                )
              : const CalendarScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (viaButton) {
      await tester.tap(find.text('calendar'));
      await tester.pumpAndSettle();
    }
  }

  Finder control() => find.byKey(kCalendarControlKey);
  Text controlText(WidgetTester tester) => tester.widget<Text>(
    find.descendant(of: control(), matching: find.byType(Text)),
  );
  GreyscaleTokens tokens(WidgetTester tester) => GreyscaleTokens.of(tester.element(control()));

  Future<void> choose(WidgetTester tester, String name, {String? tab}) async {
    await tester.tap(control());
    await tester.pumpAndSettle();
    if (tab != null) {
      await tester.tap(find.byKey(ValueKey('filter-tab-$tab')));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(name).last);
    await tester.pumpAndSettle();
  }

  /// Last month is below this one: bring the given day's cell on screen.
  Future<void> show(WidgetTester tester, int day) async {
    await tester.scrollUntilVisible(
      find.byKey(ValueKey('calendar-cell-${key(day)}')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  SegmentedDial dial(WidgetTester tester, int day) => tester.widget<SegmentedDial>(
    find.descendant(
      of: find.byKey(ValueKey('calendar-ring-${key(day)}')),
      matching: find.byType(SegmentedDial),
    ),
  );
  CalendarDayRing ring(WidgetTester tester, int day) =>
      tester.widget<CalendarDayRing>(find.byKey(ValueKey('calendar-ring-${key(day)}')));
  double opacity(WidgetTester tester, int day) =>
      tester.widget<AnimatedOpacity>(find.byKey(ValueKey('calendar-cell-${key(day)}'))).opacity;

  group('the control', () {
    testWidgets('"All tasks", quiet and regular, with no filter; the name, white and bold, with one', (tester) async {
      await open(tester);
      expect(controlText(tester).data, 'All tasks');
      expect(controlText(tester).style!.color, tokens(tester).textSecondary);
      expect(controlText(tester).style!.fontWeight, FontWeight.w400);
      expect(controlText(tester).style!.fontSize, 13);
      await choose(tester, 'Golf');
      expect(controlText(tester).data, 'Golf');
      expect(controlText(tester).style!.color, tokens(tester).textPrimary);
      expect(controlText(tester).style!.fontWeight, FontWeight.w700);
    });

    testWidgets('top right, on the chevron\'s row, 16 in, at least 44 tall', (tester) async {
      await open(tester);
      final box = tester.getRect(control());
      final text = tester.getRect(find.text('All tasks'));
      final chevron = tester.getRect(find.byIcon(Icons.arrow_back_ios_new));
      expect(box.height, greaterThanOrEqualTo(44));
      expect(390 - text.right, closeTo(16, 0.5));
      expect(box.center.dy, closeTo(chevron.center.dy, 1));
    });
  });

  group('the picker', () {
    testWidgets('"Show on the calendar", Tasks open: active tasks white, then archived grey, no "All tasks"', (tester) async {
      await open(tester);
      await tester.tap(control());
      await tester.pumpAndSettle();
      expect(find.text('Show on the calendar'), findsOneWidget);
      final t = tokens(tester);
      Text tab(String label) => tester.widget<Text>(
        find.descendant(of: find.byKey(ValueKey('filter-tab-$label')), matching: find.byType(Text)),
      );
      expect(tab('Tasks').style!.color, t.textPrimary);
      expect(tab('Habits').style!.color, t.textTertiary);
      expect(tab('Tasks').style!.fontWeight, FontWeight.w700);
      expect(tab('Habits').style!.fontWeight, FontWeight.w700);
      final answers = tester.widgetList<BlurAnswer>(find.byType(BlurAnswer)).toList();
      expect([for (final a in answers) a.item.label], ['Golf', 'Piano', 'Chess']);
      expect([for (final a in answers) a.item.quiet], [false, false, true]);
      expect([for (final a in answers) a.item.weight], everyElement(FontWeight.w400));
      expect(find.descendant(of: find.byType(BlurSheet), matching: find.text('All tasks')), findsNothing);
      // The other tab.
      await tester.tap(find.byKey(const ValueKey('filter-tab-Habits')));
      await tester.pumpAndSettle();
      expect(tab('Habits').style!.color, t.textPrimary);
      expect(tab('Tasks').style!.color, t.textTertiary);
      expect([for (final a in tester.widgetList<BlurAnswer>(find.byType(BlurAnswer))) a.item.label], ['Read', 'Walk']);
      // Back closes, and nothing is chosen.
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(BlurSheet), findsNothing);
      expect(controlText(tester).data, 'All tasks');
    });

    testWidgets('the current choice is bold; tapping it again clears the filter', (tester) async {
      await open(tester);
      await choose(tester, 'Piano');
      await tester.tap(control());
      await tester.pumpAndSettle();
      final answers = tester.widgetList<BlurAnswer>(find.byType(BlurAnswer)).toList();
      expect([for (final a in answers) a.item.weight], [FontWeight.w400, FontWeight.w700, FontWeight.w400]);
      await tester.tap(find.text('Piano').last);
      await tester.pumpAndSettle();
      expect(find.byType(BlurSheet), findsNothing);
      expect(controlText(tester).data, 'All tasks');
    });

    testWidgets('it opens on the tab of the current filter', (tester) async {
      await open(tester);
      await choose(tester, 'Read', tab: 'Habits');
      expect(controlText(tester).data, 'Read');
      await tester.tap(control());
      await tester.pumpAndSettle();
      expect([for (final a in tester.widgetList<BlurAnswer>(find.byType(BlurAnswer))) a.item.label], ['Read', 'Walk']);
    });
  });

  group('a task chosen', () {
    testWidgets('only its slice, in #ADADAD, where it falls; the habits an empty track; other days dimmed', (tester) async {
      await open(tester);
      await choose(tester, 'Golf');
      await show(tester, 2);
      final d = dial(tester, 2);
      expect(d.onlyTaskIndex, 0, reason: "Golf's slice, by its place in the day's pie");
      expect(d.onlyColor, kCalendarFilterFill);
      expect(d.onlyColor, const Color(0xFFADADAD));
      expect(d.selectedTaskIndex, isNull, reason: 'the band is not turned');
      expect(d.taskTodaySeconds, [3600, 1200, 0], reason: 'the same pie as unfiltered');
      expect(d.innerSolid, kDialEmpty);
      expect(opacity(tester, 2), 1);
      expect(opacity(tester, 3), 1);
      expect(opacity(tester, 4), kCalendarDimmed);
      expect(opacity(tester, 5), kCalendarDimmed);
      expect(ring(tester, 2).dateColor, tokens(tester).textPrimary);
      expect(ring(tester, 4).dateColor, isNull);
    });

    testWidgets("the cell's photo is the task's own, or none", (tester) async {
      await open(tester);
      // Unfiltered: the day's first photo, Piano's.
      await show(tester, 2);
      expect(ring(tester, 2).photos.first.taskId, 'piano');
      await choose(tester, 'Golf');
      await show(tester, 2);
      expect([for (final p in ring(tester, 2).photos) p.taskId], ['golf']);
      await choose(tester, 'Golf'); // clear
      await choose(tester, 'Chess');
      await show(tester, 2);
      expect(ring(tester, 2).photos, isEmpty);
    });

    testWidgets("an archived task's days are found too", (tester) async {
      await open(tester);
      await choose(tester, 'Chess');
      await show(tester, 4);
      expect(opacity(tester, 4), 1);
      expect(dial(tester, 4).onlyTaskIndex, 2);
      expect(opacity(tester, 2), kCalendarDimmed);
    });

    testWidgets("tapping a day opens the sheet on that task's first photo, its row lit", (tester) async {
      await open(tester);
      await choose(tester, 'Golf');
      await show(tester, 2);
      await tester.tap(find.byKey(ValueKey('calendar-cell-${key(2)}')));
      await tester.pumpAndSettle();
      final sheet = tester.widget<DayDetailSheet>(find.byType(DayDetailSheet));
      expect(sheet.focusTaskId, 'golf');
      final lit = tester.widget<SegmentedDial>(
        find.descendant(of: find.byKey(kDaySheetRingKey), matching: find.byType(SegmentedDial)),
      ).selectedTaskIndex;
      expect(lit, 0, reason: "Golf's photo is current, not Piano's");
    });

    testWidgets('with a habit chosen the sheet opens as it always does', (tester) async {
      await open(tester);
      await choose(tester, 'Read', tab: 'Habits');
      await show(tester, 2);
      await tester.tap(find.byKey(ValueKey('calendar-cell-${key(2)}')));
      await tester.pumpAndSettle();
      expect(tester.widget<DayDetailSheet>(find.byType(DayDetailSheet)).focusTaskId, isNull);
    });
  });

  group('a habit chosen', () {
    testWidgets('the inner ring filled where it was done, the tasks an empty track, no photo', (tester) async {
      await open(tester);
      await choose(tester, 'Read', tab: 'Habits');
      await show(tester, 3);
      expect(dial(tester, 3).innerSolid, kCalendarFilterFill);
      expect(dial(tester, 3).outerSolid, kDialEmpty);
      expect(opacity(tester, 3), 1);
      expect(ring(tester, 3).dateColor, tokens(tester).textPrimary);
      // The 2nd: Read not done (Walk was).
      expect(opacity(tester, 2), kCalendarDimmed);
      expect(dial(tester, 2).innerSolid, kDialEmpty);
      expect(ring(tester, 2).photos, isEmpty);
    });
  });

  group('month summaries', () {
    test('task: days and time; habit: days, "1 day" singular; nothing with no days or no filter', () {
      final t = tasks(), h = habits();
      expect(monthSummary(const CalendarFilter.task('golf'), month, t, h), 'Golf · 2 days · 1h 30m');
      expect(monthSummary(const CalendarFilter.task('piano'), month, t, h), 'Piano · 1 day · 20m');
      expect(monthSummary(const CalendarFilter.task('chess'), month, t, h), 'Chess · 1 day · 2h');
      expect(monthSummary(const CalendarFilter.habit('read'), month, t, h), 'Read · 1 day');
      final thisMonth = DateTime(now.year, now.month);
      expect(monthSummary(const CalendarFilter.task('golf'), thisMonth, t, h), isNull);
      expect(monthSummary(null, month, t, h), isNull);
      expect(monthSummary(const CalendarFilter.task('gone'), month, t, h), isNull);
    });

    testWidgets("on the month's title line, right, 16 in, on its baseline; none for an empty month; nothing moves", (tester) async {
      await open(tester);
      final title = find.text('${DayKey.monthName(month.month)} ${month.year}');
      await tester.scrollUntilVisible(title, 200, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      final before = tester.getRect(title);
      await choose(tester, 'Golf');
      final summary = find.text('Golf · 2 days · 1h 30m');
      expect(summary, findsOneWidget);
      expect(tester.getRect(title), before, reason: 'nothing moves');
      final s = tester.widget<Text>(summary);
      expect(s.style!.fontSize, 12);
      expect(s.style!.fontWeight, FontWeight.w700);
      expect(s.style!.color, tokens(tester).textSecondary);
      expect(390 - tester.getRect(summary).right, closeTo(16, 0.5));
      // The same baseline: 15 and 12 on one line, bottoms within a few px.
      expect((tester.getRect(summary).bottom - before.bottom).abs(), lessThan(4));
      // This month has no Golf: no summary there.
      expect(find.textContaining('Golf ·'), findsOneWidget);
    });
  });

  testWidgets('leaving the calendar resets it to All tasks', (tester) async {
    await open(tester, viaButton: true);
    await choose(tester, 'Golf');
    expect(controlText(tester).data, 'Golf');
    await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
    await tester.pumpAndSettle();
    await tester.tap(find.text('calendar'));
    await tester.pumpAndSettle();
    expect(controlText(tester).data, 'All tasks');
  });

  for (final scale in [1.0, 1.3, 2.0]) {
    testWidgets('at text size $scale: the control, the picker and the summaries fit', (tester) async {
      await open(tester, textScale: scale);
      await tester.tap(control());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Golf').last);
      await tester.pumpAndSettle();
      await show(tester, 2);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Golf · 2 days'), findsOneWidget);
    });
  }

  group('archived time stays in the record', () {
    test('the calendar pie, the day sheet and Profile totals count an archived task', () {
      final container = ProviderContainer(overrides: [
        tasksProvider.overrideWith(() => _StubTasks(tasks())),
        habitsProvider.overrideWith(() => _StubHabits(habits())),
      ]);
      addTearDown(container.dispose);
      return container.read(tasksProvider.future).then((_) {
        final day = container.read(dayHistoryProvider(key(4)));
        expect(day.taskTimes.single.name, 'Chess');
        expect(day.segments, [0, 0, 7200]);
        expect(container.read(lifetimeDurationProvider), const Duration(seconds: 3600 + 1800 + 1200 + 7200));
        // Picking is where it goes: not active, but archived.
        expect(container.read(activeTasksProvider).map((t) => t.name), ['Golf', 'Piano']);
        expect(container.read(archivedTasksProvider).map((t) => t.name), ['Chess']);
      });
    });

    testWidgets("the calendar draws an archived task's slice unfiltered", (tester) async {
      await open(tester);
      await show(tester, 4);
      expect(dial(tester, 4).taskTodaySeconds, [0, 0, 7200]);
      expect(opacity(tester, 4), 1);
    });
  });
}

class _StubTasks extends TasksController {
  _StubTasks(this._tasks);
  final List<Task> _tasks;

  @override
  Future<List<Task>> build() async => _tasks;
}

class _StubHabits extends HabitsController {
  _StubHabits(this._state);
  final HabitsState _state;

  @override
  Future<HabitsState> build() async => _state;
}
