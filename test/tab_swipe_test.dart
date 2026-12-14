import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/features/shell/how_it_works.dart';
import 'package:sondr/features/shell/main_shell.dart';
import 'package:sondr/features/timer/timer_controller.dart';
import 'package:sondr/shared/sideways_drag.dart';

/// Home · Posts · Profile side by side: a level drag on anything that is not
/// a sideways scroller of its own changes the tab, a tap on a name slides
/// there, and Home to Profile never passes Posts.
///
/// The shell here holds stand-ins; the same rules against the real three
/// screens and their four scrollers are in tab_swipe_screens_test.dart.
void main() {
  const w = 390.0, h = 844.0;
  late ProviderContainer c;
  late List<String> built;

  Future<void> pump(WidgetTester tester, {double textScale = 1.0}) async {
    tester.view.physicalSize = const Size(w * 3, h * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    built = [];
    c = ProviderContainer(overrides: [timerControllerProvider.overrideWith(_Timer.new)]);
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: MainShell(tabs: [
          _Tab('home', built),
          _Tab('posts', built, list: true),
          _Tab('profile', built, strip: true),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
  }

  _Timer timer() => c.read(timerControllerProvider.notifier) as _Timer;
  Future<void> become(WidgetTester tester, TimerState next) async {
    timer().set(next);
    await tester.pumpAndSettle();
  }

  /// The shell's own wrapper round a tab: whether it is drawn at all.
  bool drawn(WidgetTester tester, String tab) => tester
      .widget<Visibility>(find.ancestor(of: find.byKey(ValueKey('tab-$tab')), matching: find.byType(Visibility)).first)
      .visible;
  bool showing(String tab) => find.text('$tab tab').hitTestable().evaluate().isNotEmpty;
  double leftOf(WidgetTester tester, String tab) => tester.getRect(find.byKey(ValueKey('tab-$tab'))).left;
  Finder name(String label) => find.descendant(of: find.byType(TextTabBar), matching: find.text(label));
  String active(WidgetTester tester) => [
    for (final l in ['Home', 'Posts', 'Profile'])
      if (tester.widget<Text>(name(l)).style!.fontWeight == FontWeight.w700) l,
  ].single;

  /// A finger down at [from], moved by [by] in small even steps, still down.
  Future<TestGesture> dragTo(WidgetTester tester, Offset from, Offset by, {int steps = 20}) async {
    final g = await tester.startGesture(from);
    for (var i = 0; i < steps; i++) {
      await g.moveBy(by / steps.toDouble(), timeStamp: Duration(milliseconds: 40 * (i + 1)));
      await tester.pump();
    }
    return g;
  }

  /// The same, let go slowly: no fling, so where it lands is the distance.
  Future<void> swipe(WidgetTester tester, Offset from, Offset by) async {
    final g = await dragTo(tester, from, by);
    await g.up(timeStamp: const Duration(seconds: 5));
    await tester.pumpAndSettle();
  }

  // Bare background on every stand-in: clear of the list and the strip.
  const bare = Offset(300, 120);

  group('a drag on anything else changes the tab', () {
    testWidgets('left for the next, right for the one before, and it stops at both ends', (tester) async {
      await pump(tester);
      expect(active(tester), 'Home');
      await swipe(tester, bare, const Offset(-250, 0));
      expect(showing('posts'), isTrue);
      expect(showing('home'), isFalse);
      expect(c.read(selectedTabProvider), 1, reason: 'the selection follows the swipe');
      expect(active(tester), 'Posts');

      await swipe(tester, bare, const Offset(-250, 0));
      expect(showing('profile'), isTrue);
      expect(c.read(selectedTabProvider), 2);
      // The last tab: nothing further left.
      await swipe(tester, bare, const Offset(-250, 0));
      expect(showing('profile'), isTrue);
      expect(leftOf(tester, 'profile'), 0);

      await swipe(tester, bare, const Offset(250, 0));
      await swipe(tester, bare, const Offset(250, 0));
      expect(showing('home'), isTrue);
      expect(c.read(selectedTabProvider), 0);
      // The first: nothing further right.
      await swipe(tester, bare, const Offset(250, 0));
      expect(showing('home'), isTrue);
      expect(leftOf(tester, 'home'), 0);
    });

    testWidgets('the page follows the finger, and its neighbour comes with it', (tester) async {
      await pump(tester);
      final g = await dragTo(tester, bare, const Offset(-120, 0));
      // The first 18 or so are the slop; after that, point for point.
      expect(leftOf(tester, 'home'), inInclusiveRange(-120, -90));
      expect(leftOf(tester, 'posts') - leftOf(tester, 'home'), closeTo(w, 0.01));
      expect(drawn(tester, 'profile'), isFalse);
      await g.up(timeStamp: const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('a slow drag under half way settles back; a short quick one goes on', (tester) async {
      await pump(tester);
      await swipe(tester, bare, const Offset(-150, 0));
      expect(showing('home'), isTrue, reason: 'under half the width, let go slowly');
      expect(c.read(selectedTabProvider), 0);

      await tester.flingFrom(bare, const Offset(-80, 0), 1200);
      await tester.pumpAndSettle();
      expect(showing('posts'), isTrue, reason: 'a flick');
      expect(c.read(selectedTabProvider), 1);
    });

    testWidgets('the slide after letting go is 250 ms, easing out', (tester) async {
      await pump(tester);
      expect(kTabSlide, const Duration(milliseconds: 250));
      final g = await dragTo(tester, bare, const Offset(-300, 0));
      await g.up(timeStamp: const Duration(seconds: 5));
      await tester.pump();
      final start = leftOf(tester, 'posts');
      await tester.pump(const Duration(milliseconds: 125));
      final half = leftOf(tester, 'posts');
      // Ease-out: well over half the distance in the first half of the time.
      expect(half, lessThan(start * 0.4));
      expect(half, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 124));
      expect(leftOf(tester, 'posts'), greaterThan(0), reason: 'not there before 250');
      await tester.pump(const Duration(milliseconds: 2));
      expect(leftOf(tester, 'posts'), 0);
      await tester.pumpAndSettle();
    });
  });

  group('a drag begun on a sideways scroller is that scroller\'s', () {
    testWidgets('never a tab change, at its first item, at its last, and when it has too little to scroll', (tester) async {
      await pump(tester);
      await tester.tap(name('Profile'));
      await tester.pumpAndSettle();
      final strip = tester.getCenter(find.byKey(const ValueKey('strip')));
      final scroll = tester.state<ScrollableState>(
        find.descendant(of: find.byKey(const ValueKey('strip')), matching: find.byType(Scrollable)),
      );

      // At its first item, dragged the way that has nothing more to show.
      expect(scroll.position.pixels, 0);
      final g = await dragTo(tester, strip, const Offset(250, 0));
      expect(leftOf(tester, 'profile'), 0, reason: 'the tab did not start to move');
      expect(drawn(tester, 'posts'), isFalse);
      await g.up(timeStamp: const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(showing('profile'), isTrue);
      expect(c.read(selectedTabProvider), 2);

      // To its last, and on past it.
      await swipe(tester, strip, const Offset(-2000, 0));
      expect(scroll.position.pixels, scroll.position.maxScrollExtent);
      await swipe(tester, strip, const Offset(-250, 0));
      expect(showing('profile'), isTrue);
      expect(leftOf(tester, 'profile'), 0);

      // A flick at its end is no different.
      await swipe(tester, strip, const Offset(2000, 0));
      await tester.flingFrom(strip, const Offset(120, 0), 2000);
      await tester.pumpAndSettle();
      expect(showing('profile'), isTrue);
      expect(c.read(selectedTabProvider), 2);

      // A marked region with nothing in it that drags at all.
      final still = tester.getCenter(find.byKey(const ValueKey('still')));
      await swipe(tester, still, const Offset(250, 0));
      expect(showing('profile'), isTrue);
      expect(c.read(selectedTabProvider), 2);

      // And from beside them it is a tab swipe as ever.
      await swipe(tester, bare, const Offset(250, 0));
      expect(showing('posts'), isTrue);
    });
  });

  group('a tap on a name', () {
    testWidgets('slides to it over 250 ms', (tester) async {
      await pump(tester);
      await tester.tap(name('Posts'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(drawn(tester, 'home'), isTrue, reason: 'mid-slide: both in view');
      expect(drawn(tester, 'posts'), isTrue);
      expect(leftOf(tester, 'posts'), inExclusiveRange(0, w));
      expect(leftOf(tester, 'posts') - leftOf(tester, 'home'), closeTo(w, 0.01));
      await tester.pump(const Duration(milliseconds: 151));
      expect(leftOf(tester, 'posts'), 0);
      expect(drawn(tester, 'home'), isFalse);
      await tester.pumpAndSettle();
      expect(showing('posts'), isTrue);
    });

    for (final (from, to) in [('Home', 'Profile'), ('Profile', 'Home')]) {
      testWidgets('$from to $to goes directly: Posts is never drawn, and its name never lights', (tester) async {
        await pump(tester);
        if (from == 'Profile') {
          c.read(selectedTabProvider.notifier).set(2);
          await tester.pumpAndSettle();
        }
        final a = from.toLowerCase(), b = to.toLowerCase();
        await tester.tap(name(to));
        await tester.pump();
        var sawBoth = false;
        for (var ms = 0; ms <= 270; ms += 10) {
          expect(drawn(tester, 'posts'), isFalse, reason: 'Posts drawn at $ms ms');
          expect(showing('posts'), isFalse);
          expect(active(tester), isNot('Posts'), reason: 'Posts lit at $ms ms');
          if (drawn(tester, a) && drawn(tester, b)) {
            sawBoth = true;
            // The two of them edge to edge, in their usual order.
            expect(
              leftOf(tester, 'profile') - leftOf(tester, 'home'),
              closeTo(w, 0.01),
              reason: 'at $ms ms',
            );
          }
          await tester.pump(const Duration(milliseconds: 10));
        }
        expect(sawBoth, isTrue, reason: 'it slid, it did not cut');
        await tester.pumpAndSettle();
        expect(showing(b), isTrue);
        expect(active(tester), to);
        expect(leftOf(tester, b), 0);
        // And the three are back in their order: one swipe from here is Posts.
        await swipe(tester, bare, Offset(to == 'Profile' ? 250 : -250, 0));
        expect(showing('posts'), isTrue);
      });
    }

    testWidgets('held, it still opens that tab\'s how-to sheet, and the tab does not change', (tester) async {
      await pump(tester);
      await tester.longPress(name('Posts'));
      await tester.pumpAndSettle();
      expect(find.text(kHowPostsWork.first.text, findRichText: true), findsOneWidget);
      expect(c.read(selectedTabProvider), 0);
      expect(drawn(tester, 'posts'), isFalse);
    });
  });

  group('the active name', () {
    testWidgets('changes when the page settles, not while it is dragged or sliding', (tester) async {
      await pump(tester);
      final g = await dragTo(tester, bare, const Offset(-300, 0));
      expect(active(tester), 'Home', reason: 'mid-drag, well past half way');
      expect(c.read(selectedTabProvider), 0);
      await g.up(timeStamp: const Duration(seconds: 5));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(active(tester), 'Home', reason: 'still sliding');
      await tester.pumpAndSettle();
      expect(active(tester), 'Posts');
      expect(c.read(selectedTabProvider), 1);

      // A tap's slide the same.
      await tester.tap(name('Home'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(active(tester), 'Posts');
      await tester.pumpAndSettle();
      expect(active(tester), 'Home');
    });

    testWidgets('a drag that settles back never lights the other name', (tester) async {
      await pump(tester);
      final g = await dragTo(tester, bare, const Offset(-150, 0));
      await g.up(timeStamp: const Duration(seconds: 5));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 10));
        expect(active(tester), 'Home');
      }
      expect(c.read(selectedTabProvider), 0);
    });
  });

  group('a session', () {
    testWidgets('running: no swiping, held on Home', (tester) async {
      await pump(tester);
      await become(tester, const TimerState(status: TimerStatus.running));
      final g = await dragTo(tester, bare, const Offset(-300, 0));
      expect(leftOf(tester, 'home'), 0, reason: 'nothing moved under the finger');
      expect(drawn(tester, 'posts'), isFalse);
      await g.up(timeStamp: const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.flingFrom(bare, const Offset(-200, 0), 2000);
      await tester.pumpAndSettle();
      expect(showing('home'), isTrue);
      expect(c.read(selectedTabProvider), 0);
      expect(find.byType(TextTabBar), findsNothing);
    });

    testWidgets('being stopped: the same', (tester) async {
      await pump(tester);
      await become(tester, const TimerState(status: TimerStatus.paused, stopping: true));
      await swipe(tester, bare, const Offset(-300, 0));
      expect(showing('home'), isTrue);
      expect(c.read(selectedTabProvider), 0);
    });

    testWidgets('paused: the tabs are back, and so is the swipe', (tester) async {
      await pump(tester);
      await become(tester, const TimerState(status: TimerStatus.running));
      await become(tester, const TimerState(status: TimerStatus.paused));
      expect(find.byType(TextTabBar), findsOneWidget);
      await swipe(tester, bare, const Offset(-250, 0));
      expect(showing('posts'), isTrue);
      expect(active(tester), 'Posts');
    });

    testWidgets('started mid-slide: Home at once, nothing left half way', (tester) async {
      await pump(tester);
      await tester.tap(name('Profile'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      timer().set(const TimerState(status: TimerStatus.running));
      await tester.pump();
      expect(leftOf(tester, 'home'), 0);
      expect(drawn(tester, 'profile'), isFalse);
      await tester.pumpAndSettle();
      expect(showing('home'), isTrue);
      expect(c.read(selectedTabProvider), 0);
      // Paused, the three are in their order again.
      await become(tester, const TimerState(status: TimerStatus.paused));
      await swipe(tester, bare, const Offset(-250, 0));
      expect(showing('posts'), isTrue);
    });
  });

  group('up and down is never taken', () {
    ScrollPosition list(WidgetTester tester) => tester
        .state<ScrollableState>(
          find.descendant(of: find.byKey(const ValueKey('list')), matching: find.byType(Scrollable)),
        )
        .position;
    const onList = Offset(195, 500);

    testWidgets('a vertical drag scrolls the list and the tab stays', (tester) async {
      await pump(tester);
      await swipe(tester, bare, const Offset(-250, 0));
      await swipe(tester, onList, const Offset(0, -300));
      expect(list(tester).pixels, greaterThan(250));
      expect(showing('posts'), isTrue);
      expect(c.read(selectedTabProvider), 1);
    });

    for (final (what, by) in [
      ('mostly vertical', const Offset(-120, -300)),
      ('a 45° diagonal', const Offset(-250, -250)),
      ('a diagonal leaning sideways, but not clearly', const Offset(-300, -200)),
    ]) {
      testWidgets('$what: the list scrolls and the pager never moves', (tester) async {
        await pump(tester);
        await swipe(tester, bare, const Offset(-250, 0));
        final g = await tester.startGesture(onList);
        for (var i = 0; i < 20; i++) {
          await g.moveBy(by / 20.0, timeStamp: Duration(milliseconds: 40 * (i + 1)));
          await tester.pump();
          expect(leftOf(tester, 'posts'), 0, reason: 'the pager moved at step $i');
          expect(drawn(tester, 'profile'), isFalse);
        }
        expect(list(tester).pixels, greaterThan(by.dy.abs() - 40), reason: 'the list took it');
        await g.up(timeStamp: const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(showing('posts'), isTrue);
        expect(c.read(selectedTabProvider), 1);
      });
    }

    testWidgets('with no list under the finger either: a steep drag moves nothing', (tester) async {
      await pump(tester);
      for (final by in [const Offset(-60, -300), const Offset(-200, 250), const Offset(0, 300)]) {
        final g = await tester.startGesture(bare);
        for (var i = 0; i < 20; i++) {
          await g.moveBy(by / 20.0, timeStamp: Duration(milliseconds: 40 * (i + 1)));
          await tester.pump();
          expect(leftOf(tester, 'home'), 0, reason: '$by moved the pager at step $i');
          expect(drawn(tester, 'posts'), isFalse);
        }
        await g.up(timeStamp: const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(c.read(selectedTabProvider), 0);
      }
    });

    testWidgets('a clearly level drag over the list is the tab\'s, and the list stays put', (tester) async {
      await pump(tester);
      await swipe(tester, bare, const Offset(-250, 0));
      // 250 across, 100 down: within the levelness asked for.
      expect(250 / 100, greaterThanOrEqualTo(kTabSwipeLevelness));
      await swipe(tester, onList, const Offset(-250, -100));
      expect(showing('profile'), isTrue);
      expect(list(tester).pixels, 0);
    });
  });

  group('every tab stays alive', () {
    testWidgets('built once, its state and its scroll kept, its tickers and providers running', (tester) async {
      await pump(tester);
      expect(built, ['home', 'posts', 'profile'], reason: 'all three mounted from the start');
      await swipe(tester, bare, const Offset(-250, 0));
      await tester.tap(find.text('posts count 0'));
      await tester.pump();
      await swipe(tester, const Offset(195, 500), const Offset(0, -300));
      final scrolled = tester
          .state<ScrollableState>(
            find.descendant(of: find.byKey(const ValueKey('list')), matching: find.byType(Scrollable)),
          )
          .position
          .pixels;
      expect(scrolled, greaterThan(0));

      await tester.tap(name('Home'));
      await tester.pumpAndSettle();
      await tester.tap(name('Profile'));
      await tester.pumpAndSettle();
      await swipe(tester, bare, const Offset(250, 0));

      expect(showing('posts'), isTrue);
      expect(find.text('posts count 1'), findsOneWidget);
      expect(
        tester
            .state<ScrollableState>(
              find.descendant(of: find.byKey(const ValueKey('list')), matching: find.byType(Scrollable)),
            )
            .position
            .pixels,
        scrolled,
      );
      expect(built, ['home', 'posts', 'profile'], reason: 'none was ever built again from nothing');

      // Out of view is not paused: Riverpod 3 pauses a widget's providers
      // with its TickerMode, and a tab's timers and listeners must run on.
      for (final t in ['home', 'profile']) {
        expect(drawn(tester, t), isFalse);
        expect(TickerMode.valuesOf(tester.element(find.byKey(ValueKey('tab-$t')))).enabled, isTrue, reason: t);
      }
      // But it takes no touches where it is not seen.
      expect(find.text('home tab').hitTestable(), findsNothing);
    });

    testWidgets('a flow moving the shell lands there', (tester) async {
      await pump(tester);
      c.read(selectedTabProvider.notifier).set(1);
      await tester.pumpAndSettle();
      expect(showing('posts'), isTrue);
      expect(active(tester), 'Posts');
    });
  });

  group('layout', () {
    for (final ts in [0.824, 1.0, 1.235]) {
      testWidgets('at textScaler $ts: nothing overflows at rest, mid-drag or mid-slide, and every page is the body', (tester) async {
        await pump(tester, textScale: ts);
        final body = tester.getRect(find.byKey(const ValueKey('tab-home')));
        expect(body.left, 0);
        expect(body.width, w);
        expect(body.bottom, tester.getRect(find.byType(TextTabBar)).top);
        for (final l in ['Home', 'Posts', 'Profile']) {
          final bar = tester.getRect(find.byType(TextTabBar));
          final at = tester.getRect(name(l));
          expect(at.top, greaterThanOrEqualTo(bar.top), reason: '$l inside the bar');
          expect(at.bottom, lessThanOrEqualTo(bar.bottom));
        }
        final g = await dragTo(tester, bare, const Offset(-200, 0));
        expect(tester.takeException(), isNull);
        expect(tester.getSize(find.byKey(const ValueKey('tab-posts'))), body.size);
        await g.up(timeStamp: const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(tester.getRect(find.byKey(const ValueKey('tab-posts'))), body);
        await tester.tap(name('Profile'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        expect(tester.getRect(find.byKey(const ValueKey('tab-profile'))), body);
        expect(tester.takeException(), isNull);
      });
    }
  });
}

class _Timer extends TimerController {
  @override
  TimerState build() => const TimerState();

  void set(TimerState next) => state = next;
}

/// A stand-in tab: its name, a counter to prove its state is kept, and
/// optionally a vertical list or a marked sideways strip.
class _Tab extends StatefulWidget {
  _Tab(this.name, this.built, {this.list = false, this.strip = false}) : super(key: ValueKey('tab-$name'));

  final String name;
  final List<String> built;
  final bool list;
  final bool strip;

  @override
  State<_Tab> createState() => _TabState();
}

class _TabState extends State<_Tab> {
  int _count = 0;

  @override
  void initState() {
    super.initState();
    widget.built.add(widget.name);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 160),
        Center(child: Text('${widget.name} tab')),
        GestureDetector(
          onTap: () => setState(() => _count++),
          child: Center(child: Text('${widget.name} count $_count')),
        ),
        if (widget.strip) ...[
          OwnsSidewaysDrag(
            child: SingleChildScrollView(
              key: const ValueKey('strip'),
              scrollDirection: Axis.horizontal,
              physics: const ClampingScrollPhysics(),
              child: Row(children: [for (var i = 0; i < 12; i++) SizedBox(width: 90, height: 90, child: Text('tile $i'))]),
            ),
          ),
          const OwnsSidewaysDrag(
            child: SizedBox(key: ValueKey('still'), height: 90),
          ),
        ],
        if (widget.list)
          Expanded(
            child: ListView.builder(
              key: const ValueKey('list'),
              itemCount: 60,
              itemExtent: 48,
              itemBuilder: (_, i) => Text('row $i'),
            ),
          )
        else
          const Spacer(),
      ],
    );
  }
}
