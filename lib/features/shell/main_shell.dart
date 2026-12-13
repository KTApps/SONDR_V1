import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/greyscale_tokens.dart';
import '../../shared/sideways_drag.dart';
import '../feed/feed_screen.dart';
import '../profile/profile_screen.dart';
import '../timer/timer_controller.dart';
import '../timer/timer_screen.dart';
import 'how_it_works.dart';

/// The selected bottom-tab index (0 Home · 1 Posts · 2 Profile). A provider so a
/// flow can jump the shell to a tab — e.g. landing on Posts after creating a
/// milestone post — not just the tab bar's own taps.
class SelectedTab extends Notifier<int> {
  @override
  int build() => 0;

  void set(int index) => state = index;
}

final selectedTabProvider = NotifierProvider<SelectedTab, int>(SelectedTab.new);

/// How long a tab takes to slide in, by swipe or by tap.
const Duration kTabSlide = Duration(milliseconds: 250);

/// How much further sideways than up or down a drag must have gone, at the
/// moment it has gone far enough to count, to change the tab: twice, which is
/// within about 27° of level. Anything steeper is the page's own scroll.
const double kTabSwipeLevelness = 2;

/// A release faster than this (points a second) goes to the next tab in its
/// direction however short the drag; a slower one goes to the nearer tab.
const double _kTabFling = 300;

/// Root tab shell: Home · Posts · Profile, side by side and swipeable.
///
/// All three tabs stay mounted with their animations and providers running,
/// as the [IndexedStack] this replaced kept them, so the running timer (and
/// any scroll position) survives tab switches; the ones off screen are not
/// painted and take no touches. While a session runs — and while it is being
/// stopped — the bar is hidden, swiping is off and the shell is held on
/// Home. A paused session lets go, so the tabs work; resuming brings Home
/// forward again, whether from Home or from the Lock Screen.
///
/// Not a [PageView]. Home to Profile has to arrive without passing through
/// Posts, and a PageView animates through every page between two; and its
/// drag is a scrollable's, which takes the first 18 points in either
/// direction rather than only a level one.
class MainShell extends ConsumerStatefulWidget {
  const MainShell({super.key, @visibleForTesting this.tabs});

  static const _tabs = [TimerScreen(), FeedScreen(), ProfileScreen()];

  /// Stand-ins for the three screens, so a test can hold the shell without
  /// the Firebase each of them wants.
  final List<Widget>? tabs;

  @override
  ConsumerState<MainShell> createState() => _MainShellState();
}

class _MainShellState extends ConsumerState<MainShell>
    with SingleTickerProviderStateMixin {
  static const List<int> _inOrder = [0, 1, 2];

  /// The tabs side by side, in the order they slide past. All three, except
  /// for the length of a Home ↔ Profile slide, when it is those two alone:
  /// Posts is not between them, so it is never passed.
  List<int> _track = _inOrder;

  /// Where the view is along [_track]: 0 is its first tab, 1 its second.
  late final AnimationController _pos;

  /// The tab the view last came to rest on — what the bar shows as active.
  /// It changes when a slide lands, never part-way through one.
  late int _settled;

  /// The tab a slide in progress is heading for.
  int? _heading;

  bool _dragging = false;

  bool get _held => ref.read(timerControllerProvider).holdsHome;

  @override
  void initState() {
    super.initState();
    _settled = _held ? 0 : ref.read(selectedTabProvider);
    _pos = AnimationController(
      vsync: this,
      lowerBound: 0,
      upperBound: 2,
      value: _settled.toDouble(),
    );
  }

  @override
  void dispose() {
    _pos.dispose();
    super.dispose();
  }

  /// There, at once.
  void _snap(int tab) {
    _pos.stop();
    _dragging = false;
    _heading = null;
    setState(() {
      _track = _inOrder;
      _settled = tab;
    });
    _pos.value = tab.toDouble();
  }

  void _slide(double to, int tab) {
    _heading = tab;
    _pos.animateTo(to, duration: kTabSlide, curve: Curves.easeOut).then((_) {
      // Only a slide that ran to its end: a cancelled one never gets here.
      if (!mounted || _heading != tab) return;
      _snap(tab);
      // A swipe moves the view first and the selection after it.
      if (ref.read(selectedTabProvider) != tab) {
        ref.read(selectedTabProvider.notifier).set(tab);
      }
    });
  }

  /// Slide to [tab]: a tap on its name, or a flow moving the shell.
  void _go(int tab) {
    if (_heading == tab) return;
    if (_heading == null && !_dragging && _settled == tab) return;
    _dragging = false;
    if (_track.length == 2) {
      // Mid-way between Home and Profile and sent back: the same two.
      if (_track.contains(tab)) {
        _slide(_track.indexOf(tab).toDouble(), tab);
        return;
      }
      _snap(_heading ?? _settled);
    }
    if (!_pos.isAnimating && (tab - _settled).abs() == 2) {
      // Home ↔ Profile, directly: the two of them side by side for the
      // length of the slide, in their usual order.
      setState(() => _track = const [0, 2]);
      _pos.value = _track.indexOf(_settled).toDouble();
      _slide(_track.indexOf(tab).toDouble(), tab);
      return;
    }
    _slide(tab.toDouble(), tab);
  }

  void _dragBegan(DragStartDetails _) {
    // A direct slide is over in a quarter of a second; it is not grabbed.
    if (_track.length == 2) return;
    _pos.stop();
    _heading = null;
    _dragging = true;
  }

  void _dragged(DragUpdateDetails d) {
    if (!_dragging) return;
    final width = context.size?.width ?? 0;
    if (width <= 0) return;
    // Stops at the first and last tab: the controller's own bounds.
    _pos.value -= (d.primaryDelta ?? 0) / width;
  }

  void _dragEnded([DragEndDetails? d]) {
    if (!_dragging) return;
    _dragging = false;
    final at = _pos.value;
    final v = d?.primaryVelocity ?? 0;
    final int to;
    if (v.abs() > _kTabFling) {
      to = (v < 0 ? at.floor() + 1 : at.ceil() - 1).clamp(0, 2);
    } else {
      to = at.round();
    }
    _slide(to.toDouble(), to);
  }

  Widget _page(int i, Widget tab) {
    final slot = _track.indexOf(i);
    final offset = slot < 0 ? null : slot - _pos.value;
    final visible = offset != null && offset.abs() < 1;
    return FractionalTranslation(
      translation: Offset(visible ? offset : 0, 0),
      // Everything [IndexedStack] maintained for a tab out of view, less
      // its touches and its semantics, which the stack withheld itself.
      child: Visibility(
        visible: visible,
        maintainState: true,
        maintainAnimation: true,
        maintainSize: true,
        // Its own layer: a slide moves two finished pictures rather than
        // painting two screens again every frame.
        child: RepaintBoundary(child: tab),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final held = ref.watch(
      timerControllerProvider.select((t) => t.holdsHome),
    );
    // A session that starts running — Start, Resume, or a Resume from the
    // Lock Screen read on the way back in — brings Home forward, so letting
    // go on the next pause lands there rather than on the tab left behind.
    // Letting go shows whatever was selected while it was held.
    ref.listen(timerControllerProvider.select((t) => t.holdsHome), (was, now) {
      if (now && was != true) {
        ref.read(selectedTabProvider.notifier).set(0);
        _snap(0);
      } else if (!now) {
        _snap(ref.read(selectedTabProvider));
      }
    });
    // Held on Home while the session runs, never another tab caught
    // behind the hidden bar.
    ref.listen(selectedTabProvider, (_, now) {
      if (!_held) _go(now);
    });

    final tabs = widget.tabs ?? MainShell._tabs;
    return Scaffold(
      body: RawGestureDetector(
        // The whole body, bare background included.
        behavior: HitTestBehavior.opaque,
        gestures: held
            ? const {}
            : {
                _TabSwipeRecognizer:
                    GestureRecognizerFactoryWithHandlers<_TabSwipeRecognizer>(
                      () => _TabSwipeRecognizer(debugOwner: this),
                      (r) => r
                        ..onStart = _dragBegan
                        ..onUpdate = _dragged
                        ..onEnd = _dragEnded
                        ..onCancel = _dragEnded,
                    ),
              },
        child: ClipRect(
          child: AnimatedBuilder(
            animation: _pos,
            builder: (context, _) => Stack(
              fit: StackFit.expand,
              children: [
                for (var i = 0; i < tabs.length; i++) _page(i, tabs[i]),
              ],
            ),
          ),
        ),
      ),
      // Slim, text-only tab bar (no icons) — reclaims vertical space and keeps
      // the minimal greyscale identity.
      bottomNavigationBar: held
          ? null
          : TextTabBar(
              currentIndex: _settled,
              onSelect: (i) => ref.read(selectedTabProvider.notifier).set(i),
            ),
    );
  }
}

/// The tab swipe: a sideways drag that is clearly sideways, begun anywhere
/// that is not a sideways scroller of its own.
class _TabSwipeRecognizer extends HorizontalDragGestureRecognizer {
  _TabSwipeRecognizer({super.debugOwner}) {
    // Alone in the arena a drag recognizer wins on touch-down, before the
    // finger has shown which way it is going. Wait for it to show.
    onlyAcceptDragOnThreshold = true;
  }

  /// How far the finger has come since it went down, both ways.
  Offset _moved = Offset.zero;

  @override
  bool isPointerAllowed(PointerEvent event) {
    // Begun on a pager, a strip or the dial's centre: theirs from the first
    // item to the last, so this never enters the arena for it.
    if (OwnsSidewaysDrag.claims(event.position, event.viewId)) return false;
    return super.isPointerAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _moved = Offset.zero;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) _moved += event.delta;
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    // Far enough, and level. A diagonal never claims the drag, so a list
    // under the finger takes it as a scroll as soon as it has gone far
    // enough downwards.
    return super.hasSufficientGlobalDistanceToAccept(
          pointerDeviceKind,
          deviceTouchSlop,
        ) &&
        _moved.dx.abs() >= _moved.dy.abs() * kTabSwipeLevelness;
  }
}

/// A minimal text-only bottom tab bar: "Home · Posts · Profile" as labels, no
/// icons. Public only so a test can pump it without the three tab screens
/// (and the Firebase each of them wants) coming with it. The selected tab is brighter (white, bold) with a short underline;
/// unselected tabs are dim grey. Pure greyscale, surface-toned, and slim.
class TextTabBar extends StatelessWidget {
  const TextTabBar({
    super.key,
    required int this.currentIndex,
    required ValueChanged<int> this.onSelect,
  });

  /// The three names alone, where the bar would be: all in the text tone,
  /// none selected, none a tap target. The same layout as the bar, so they
  /// sit exactly where its labels do at every text size.
  const TextTabBar.names({super.key}) : currentIndex = null, onSelect = null;

  final int? currentIndex;
  final ValueChanged<int>? onSelect;

  static const List<String> _labels = ['Home', 'Posts', 'Profile'];

  static const double _height = 40;
  static const double _nameSize = 13;
  static const double _nameToUnderline = 4;
  static const double _underline = 2;

  /// How far below the bar's top edge its names begin, at this text size —
  /// for something on the page above that is placed against the names
  /// rather than against the bar.
  static double namesTop(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(
        text: _labels.first,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          fontSize: _nameSize,
          fontWeight: FontWeight.w500,
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final height = painter.height;
    painter.dispose();
    return (_height - (height + _nameToUnderline + _underline)) / 2;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);

    return Material(
      color: tokens.background,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: _height,
          child: Row(
            children: [
              for (var i = 0; i < _labels.length; i++)
                Expanded(
                  child: onSelect == null
                      ? _TabLabel(
                          text: _labels[i],
                          selected: false,
                          style: theme.textTheme.labelLarge,
                          activeColor: tokens.textPrimary,
                          inactiveColor: tokens.textPrimary,
                        )
                      :
                  // A GestureDetector, not an InkWell. Material ink draws a
                  // HIGHLIGHT across the whole of its bounds as well as the
                  // ripple, and the bounds here are the full tab cell — so a
                  // tap flashed a grey rectangle over the tab. Switching tabs
                  // is instant and the selected tab already says so with its
                  // weight and underline; there is nothing for a ripple to
                  // report.
                  //
                  // `opaque` keeps the tap target exactly what it was: the
                  // whole cell, label and padding alike, not just the glyphs.
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onSelect!(i),
                    // Held: how this tab works. The tap is unchanged.
                    onLongPress: () {
                      HapticFeedback.lightImpact();
                      showHowToSheet(context, HowToTab.values[i]);
                    },
                    child: _TabLabel(
                      text: _labels[i],
                      selected: i == currentIndex,
                      style: theme.textTheme.labelLarge,
                      activeColor: tokens.textPrimary,
                      inactiveColor: tokens.textTertiary,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TabLabel extends StatelessWidget {
  const _TabLabel({
    required this.text,
    required this.selected,
    required this.style,
    required this.activeColor,
    required this.inactiveColor,
  });

  final String text;
  final bool selected;
  final TextStyle? style;
  final Color activeColor;
  final Color inactiveColor;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          text,
          style: style?.copyWith(
            fontSize: TextTabBar._nameSize,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? activeColor : inactiveColor,
          ),
        ),
        const SizedBox(height: TextTabBar._nameToUnderline),
        // Short underline only under the selected tab.
        Container(
          height: TextTabBar._underline,
          width: 16,
          decoration: BoxDecoration(
            color: selected ? activeColor : Colors.transparent,
            borderRadius: BorderRadius.circular(1),
          ),
        ),
      ],
    );
  }
}
