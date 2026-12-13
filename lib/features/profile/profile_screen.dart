import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend.dart';
import '../../core/theme/greyscale_tokens.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/figma_scale.dart';
import '../debug/position_readout.dart';
import '../../shared/cached_photo.dart';
import '../../shared/ring/progress_ring.dart';
import '../../shared/ring/ring_metrics.dart';
import '../../shared/sideways_drag.dart';
import '../auth/account_screen.dart';
import '../auth/account_switch.dart';
import '../auth/guest_prompts.dart';
import '../auth/models/profile.dart';
import '../auth/profile_repository.dart';
import '../friends/friends_repository.dart';
import '../friends/friends_screen.dart';
import '../habits/habits_providers.dart';
import '../feed/widgets/milestone_cover.dart';
import '../photos/your_work_screen.dart';
import '../shell/main_shell.dart';
import '../photos/models/photo.dart';
import '../photos/photos_repository.dart';
import '../photos/photo_viewer_sets.dart';
import '../photos/photo_viewer.dart';
import '../tasks/models/task.dart';
import '../tasks/tasks_providers.dart';
import 'milestone_strip.dart';
import 'profile_metrics.dart';
import 'profile_photo.dart';
import 'profile_providers.dart';

// Photo tints — the near-raw whisper the day-detail thumbnails use, so the
// hero's face and the milestone strip sit in the same family as every other
// photo surface.
const double _kPhotoSaturation = kProfilePhotoSaturation;
const Color _kPhotoTint = kProfilePhotoTint;

/// The Milestones strip: four equal squares across the content width.
///
/// Four slots whatever the collage holds, so the row keeps one height and one
/// rhythm — a newest collage of two photos fills the first two slots and
/// leaves the rest as space rather than stretching two photos across the whole
/// page. Each slot is a flex share, so the squares size themselves to the
/// gutter instead of to a number: ≈79 on a 393 screen.
/// The page's composition, calibrated on an iPhone 13 Pro (390x844, a 47 top
/// inset and the tab bar at 770, leaving 723 of content).
///
/// EVERY gap here is fixed, and the column is top-anchored. There is no
/// Spacer, no Expanded and no flexible break anywhere in it — flex is what
/// pooled the slack into a void, whether it was spread evenly (45pt chasms
/// between sections) or left to collect at the foot (a 160pt cavern). One row
/// of four photos leaves slack on this device, and the slack belongs in
/// [_kTopMargin]: above the emblem it reads as margin, which is what empty
/// space at the top of a page is for.
///
/// There is LESS of it than the mock estimated. Flutter's text boxes run
/// about 34 taller in total than the nominal sizes — `titleLarge` carries no
/// height factor, so a 20 heading measures nearer 24 — and the margin is what
/// pays for that, since absorbing is its whole job. Every other gap below is
/// the mock's number untouched.
///
/// These are the mock's numbers, not the 6/12/24 ladder's. They are named so
/// the next page does not inherit them by accident.
///
/// The margin gave up another 9 when the gap above each heading went to 14,
/// and 46 is the floor the composition allows — a point less and the emblem
/// rides up into the status bar.
/// The page's horizontal content margin. Everything sits inside it EXCEPT the
/// two horizontal scrollers, which span the full screen and carry it as their
/// own leading and trailing scroll padding — so a strip starts on the margin
/// but can be dragged clear of it, and its last item can come to rest there
/// too. A scroller that stopped at the content box looked like a list with
/// nothing after it.
const double _kGutter = kProfileGutter;

const double _kTopMargin = kProfileTopMargin;
const double _kEmblemSize = kProfileEmblemSize;



/// Handle to subtitle: a PAIR gap, and the tightest number on the page.
///
/// Below [kSpacingPair] deliberately. The two lines are one unit — a name and
/// what the name is doing — and anything looser let the subtitle drift into
/// being its own announcement.
const double _kHandleToSubline = kProfileHandleToSubline;
const double _kStatGap = kProfileStatGap;
const double _kBreak = kProfileBreak;
/// The gap ABOVE a heading, between the line and the words. Smaller than
/// every gap BELOW a heading (20 at the tightest), so a heading stays bound
/// to the content it introduces rather than to the rule above it.
const double _kUnderHairline = kProfileUnderHairline;
const double _kHeadingToPhotos = kProfileHeadingToPhotos;
const double _kHeadingToRings = kProfileHeadingToRings;

/// Section headings take the app's Heading token — the same 20/bold Home puts
/// on "Last 10 days".
const double _kHeadingSize = kProfileHeadingSize;


/// The counts beside them.
const double _kCountSize = kProfileCountSize;

/// The stats' figures and their labels.
const double _kStatFigureSize = kProfileStatFigureSize;
const double _kStatLabelSize = kProfileStatLabelSize;

/// The hairline. Darker than [GreyscaleTokens.ringTrack], which is a RING
/// tone: a rule between sections should part them without being read as one
/// more thing on the page.
const Color _kHairline = kProfileHairline;

/// The in-progress rings: the tile's width and the gap between tiles. About
/// four fit the content width and the fifth peeks, which is the only thing
/// telling you the row scrolls.
const double _kRingTileWidth = 72;
const double _kRingGap = 14;

/// The gap between the Milestones strip's tiles. The tiles themselves are
/// [ProfileStripTile], shared with the profile of another person.
const double _kStripGap = kProfileStripGap;

/// The Profile tab: who you are, then what you are climbing toward.
///
/// One hero emblem — a grey progress ring with your newest capture at its
/// centre — then the handle, the three figures, and the rest of the page as
/// borderless sections at one rhythm. The account block is the last of those
/// sections rather than something pinned to the bottom of the screen, which is
/// what left a dead void above it when the content above was short.
///
/// NOT a photo grid.
class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The account is changing hands: nothing of the old one is drawn,
    // and nothing of the new one until its data is in.
    if (ref.watch(accountSwitchingProvider)) {
      return const Scaffold(body: SizedBox.expand());
    }
    final lifetime = ref.watch(lifetimeDurationProvider);
    final streak = ref.watch(habitStreakProvider);
    final milestones = ref.watch(milestonesReachedProvider);
    // Active only: an archived task is not something you are in the middle of.
    final tasks = ref.watch(activeTasksProvider);
    final scale = figmaScale(context);

    final handle = ref.watch(currentProfileProvider).value?.username ?? '';
    // Read here, above the SafeArea that consumes it.
    final topInset = MediaQuery.paddingOf(context).top;

    return Scaffold(
      // No AppBar — the redundant "Profile" title is removed (matches Feed).
      // The readout is a QA overlay and a no-op in any normal build; see
      // PositionReadout.
      body: PositionReadout(
        title: 'PROFILE',
        targets: () => [
          ReadoutTarget('emblem   ', probeType('ProgressRing')),
          if (handle.isNotEmpty) ReadoutTarget('handle   ', probeText(handle)),
          ReadoutTarget('subtitle ', probeText('milestone')),
          ReadoutTarget('figures  ', probeType('_EffortSummary')),
          ReadoutTarget('hairline1', probeHairline()),
          ReadoutTarget('Friends  ', probeText('Friends')),
          ReadoutTarget('hairline2', probeHairline(), index: 1),
          ReadoutTarget('Mstones  ', probeText('Milestones')),
          ReadoutTarget('strip    ', probeType('_GalleryThumb')),
          ReadoutTarget('hairline3', probeHairline(), index: 2),
          ReadoutTarget('InProg   ', probeText('In progress')),
          ReadoutTarget('ringRow  ', probeType('_TaskTile')),
          // The first tile's name, which is the line this page's bottom edge
          // is specified in.
          if (tasks.isNotEmpty)
            ReadoutTarget('ringLabel', probeText(tasks.first.name)),
        ],
        child: SafeArea(
        // The viewport, measured. Everything about where the fold falls comes
        // from this number rather than from a guess about the device.
        child: GuestScrollHint(
          child: LayoutBuilder(
          builder: (context, viewport) {
            // The pin exists to put the ring labels on Home's line. With no
            // ring row there is no label to pin, and pinning anyway is what
            // inflated the hero on a guest's page: the same target height,
            // a third less content, and two flexible gaps to swallow the
            // difference.
            // Whether the pin is worth having is decided at layout time,
            // from the column's measured height — see [_FirstScreen]. All
            // that is settled here is whether there is a label to aim at.
            final canPin = tasks.isNotEmpty;
            // Floor, then up to the ceiling — and no further. A LOOSE
            // Flexible takes min(its child, its share), so the gap is
            // clamped to [kProfileHeroGapMin, kProfileHeroGapMax] by the layout rather
            // than by arithmetic, and the share it declines stays in the
            // column's remaining space. Start-aligned, that remainder
            // collects after the last child: the bottom of the first screen.
            final heroGap = [
              SizedBox(height: kProfileHeroGapMin * scale),
              Flexible(
                child: ProfileCappedSlack((kProfileHeroGapMax - kProfileHeroGapMin) * scale),
              ),
            ];

            return SingleChildScrollView(
            // Clamping, not bouncing. The page genuinely runs past the
            // viewport now; on iOS a bounce at the top of a page this
            // deliberately composed reads as slack.
            physics: const ClampingScrollPhysics(),
            // NO blanket horizontal padding. The gutter is applied per child
            // instead, so the two scrollers can span the whole screen while
            // the headings and hairlines stay in the content box.
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // THE FIRST SCREEN. Floored to the viewport's own height
                  // so whatever follows begins past the bottom edge of
                  // whatever device this is — a fixed spacer would have been
                  // right on one phone and wrong on every other.
                  //
                  // Top-anchored, and every gap inside it a fixed SizedBox.
                  // There is no Spacer, no Expanded and no flexible break
                  // here: flex is what pooled the slack into a void, spread
                  // evenly as chasms between the sections or left to collect
                  // at the foot as a cavern. The slack lives in the top
                  // margin above the emblem instead, where empty space at the
                  // top of a page reads as margin.
                  ProfileFirstScreen(
                    pin: profileFirstScreenHeight(context, topInset),
                    viewport: viewport.maxHeight,
                    gapFloor: kProfileHeroGapMin * scale,
                    gapCeiling: kProfileHeroGapMax * scale,
                    gapUnpinned: kProfileHeroGap * scale,
                    canPin: canPin,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(height: _kTopMargin * scale),
                        const _Gutter(child: _HeroEmblem()),
                        // The two flexible gaps, either side of the
                        // handle-and-subtitle pair. Siblings in ONE column,
                        // because flex only equalises siblings — which is
                        // why the pair is its own widget rather than the
                        // hero being one block with a gap inside it.
                        ...heroGap,
                        const _Gutter(child: _HeroCaption()),
                        ...heroGap,
                        _Gutter(
                          child: _EffortSummary(
                            lifetime: lifetime,
                            streak: streak,
                            milestones: milestones,
                          ),
                        ),
                        SizedBox(height: _kBreak * scale),
                        const _Gutter(child: _Hairline()),
                        SizedBox(height: _kUnderHairline * scale),
                        const _Gutter(child: _FriendsRow()),
                        SizedBox(height: _kBreak * scale),
                        const _Gutter(child: _Hairline()),
                        SizedBox(height: _kUnderHairline * scale),
                        // Its heading keeps the gutter; its strip does not.
                        const _MilestonesRow(),
                        SizedBox(height: _kBreak * scale),
                        const _Gutter(child: _Hairline()),
                        SizedBox(height: _kUnderHairline * scale),
                        // The last thing on the first screen: what the
                        // guest's hint has to stand clear of.
                        GuestScrollHintClearOf(
                          child: _TasksInProgress(tasks: tasks),
                        ),
                        SizedBox(height: kProfileTabClearance * scale),
                      ],
                    ),
                  ),
                  // BELOW THE FOLD. Signed in, the email, Sign out and the
                  // QA word — things you go looking for, never the first
                  // thing the page offers.
                  const _Gutter(child: _Section(child: AccountBody())),
                  SizedBox(height: kSpacingBase * scale),
                ],
              ),
            );
          },
        ),
        ),
        ),
      ),
    );
  }
}

/// What a guest reads at the foot of their Profile.
const String kGuestScrollHint = 'Scroll down to create your account';
const Key kGuestScrollHintKey = Key('guest-scroll-hint');

/// How far the hint's baseline stands above the top of the tab names.
const double kGuestScrollHintRise = 24;

/// Scrolled further than this, the hint has said what it had to.
const double kGuestScrollHintReach = 8;

const Duration kGuestScrollHintFade = Duration(milliseconds: 200);

/// A guest's Profile says where the account is: one line over the foot of
/// the page, there while the page is at its top and gone once it is scrolled.
///
/// Over the page, not in it. The first screen is composed to the point — its
/// last line clears the foot by [kProfileTabClearance] — and a line added to
/// the column would move every pin on it. So it is laid over the scroll view
/// and takes no touches, and where the page's own last line already reaches
/// the place it would stand, it is not shown at all: that line's block is
/// whatever the page wraps in [GuestScrollHintClearOf], measured after
/// layout rather than assumed.
///
/// Placed against the tab names, which are the next thing down: its
/// baseline is [kGuestScrollHintRise] above their top at every text size.
class GuestScrollHint extends ConsumerStatefulWidget {
  const GuestScrollHint({super.key, required this.child});

  /// The page: a vertical scroll view somewhere inside.
  final Widget child;

  @override
  ConsumerState<GuestScrollHint> createState() => _GuestScrollHintState();
}

/// Marks the last thing on the first screen, which the hint must stand
/// clear of. Inside a [GuestScrollHint]; anywhere else it is just its child.
class GuestScrollHintClearOf extends StatelessWidget {
  const GuestScrollHintClearOf({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<_GuestScrollHintScope>();
    return scope == null
        ? child
        : _PaintProbe(key: scope.above, onPaint: scope.moved, child: child);
  }
}

class _GuestScrollHintScope extends InheritedWidget {
  const _GuestScrollHintScope({
    required this.above,
    required this.moved,
    required super.child,
  });

  final GlobalKey above;
  final VoidCallback moved;

  @override
  bool updateShouldNotify(_GuestScrollHintScope old) =>
      above != old.above || moved != old.moved;
}

/// Says when its child has been painted — which is every time it could have
/// moved. The block the hint stands clear of is pushed down by things that
/// arrive on their own and rebuild nothing here (the milestone strip, once
/// its photos are in), so a measurement taken on build alone goes stale.
class _PaintProbe extends SingleChildRenderObjectWidget {
  const _PaintProbe({super.key, required this.onPaint, required super.child});

  final VoidCallback onPaint;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPaintProbe(onPaint);

  @override
  void updateRenderObject(BuildContext context, covariant RenderObject renderObject) {
    (renderObject as _RenderPaintProbe).onPaint = onPaint;
  }
}

class _RenderPaintProbe extends RenderProxyBox {
  _RenderPaintProbe(this.onPaint);

  VoidCallback onPaint;

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    onPaint();
  }
}

class _GuestScrollHintState extends ConsumerState<GuestScrollHint> {
  final GlobalKey _hint = GlobalKey();
  final GlobalKey _above = GlobalKey();

  /// How far the page is scrolled.
  double _scrolled = 0;

  /// Whether the hint stands clear of the page's last line. False until it
  /// has been measured, so it fades in where it fits and never flashes
  /// where it does not.
  bool _clear = false;

  bool _onScroll(ScrollNotification n) {
    // The page's own scroll: not a strip's inside it.
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    final was = _scrolled > kGuestScrollHintReach;
    _scrolled = n.metrics.pixels;
    if (was != (_scrolled > kGuestScrollHintReach)) setState(() {});
    return false;
  }

  bool _measuring = false;

  /// After this frame, once: called from build and from paint alike.
  void _measureSoon() {
    if (_measuring) return;
    _measuring = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measuring = false;
      _measure();
    });
  }

  void _measure() {
    if (!mounted || !ref.read(isGuestProvider)) return;
    final me = context.findRenderObject();
    final above = _above.currentContext?.findRenderObject();
    final hint = _hint.currentContext?.findRenderObject();
    if (me is! RenderBox || above is! RenderBox || hint is! RenderBox) return;
    if (!above.hasSize || !hint.hasSize) return;
    // Where the last line ends with the page at its top, wherever it is now.
    final end = above.localToGlobal(Offset(0, above.size.height), ancestor: me).dy + _scrolled;
    final top = hint.localToGlobal(Offset.zero, ancestor: me).dy;
    final clear = end <= top;
    if (clear != _clear) setState(() => _clear = clear);
  }

  @override
  Widget build(BuildContext context) {
    final guest = ref.watch(isGuestProvider);
    final tokens = GreyscaleTokens.of(context);
    final scale = figmaScale(context);
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
      fontSize: 13 * scale,
      color: tokens.textPrimary,
    );

    double? bottom;
    if (guest) {
      final painter = TextPainter(
        text: TextSpan(text: kGuestScrollHint, style: style),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final underBaseline = painter.height -
          painter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
      painter.dispose();
      // The page ends where the tab bar begins, so the names' top is that
      // far below this box's foot.
      bottom = kGuestScrollHintRise - TextTabBar.namesTop(context) - underBaseline;
      // After every layout that could have moved the hint: the text size,
      // the screen. The page's side of it reports itself, as it is painted.
      _measureSoon();
    }

    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _GuestScrollHintScope(above: _above, moved: _measureSoon, child: widget.child),
          if (guest)
            Positioned(
              left: 0,
              right: 0,
              bottom: bottom,
              child: IgnorePointer(
                key: kGuestScrollHintKey,
                child: AnimatedOpacity(
                  opacity: _clear && _scrolled <= kGuestScrollHintReach ? 1 : 0,
                  duration: kGuestScrollHintFade,
                  child: Text(
                    kGuestScrollHint,
                    key: _hint,
                    maxLines: 1,
                    softWrap: false,
                    textAlign: TextAlign.center,
                    style: style,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Gutter extends StatelessWidget {
  const _Gutter({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(horizontal: _kGutter * figmaScale(context)),
    child: child,
  );
}

/// The line itself. Unscaled: a hairline is a hairline at every screen size.
class _Hairline extends StatelessWidget {
  const _Hairline();

  @override
  Widget build(BuildContext context) =>
      const SizedBox(height: 1, child: ColoredBox(color: _kHairline));
}

/// A section break: one hairline, closer to what came before it than to what
/// comes after.
///
/// Sections are borderless — no cards, no fills, nothing that signals
/// "tappable" around something that isn't — so the only thing between them is
/// a single track-toned line.
///
/// The gaps are deliberately NOT equal. 12 above the line and 24 below it
/// means a heading has more space over it than under it, so it hugs the
/// content it introduces instead of floating between two sections; a break
/// that was 24 either way read as a divider belonging to neither. It also
/// gives the page back 48, which is the difference between one screen and a
/// scroll on most devices. Every break is identical, which is what keeps one
/// rhythm from the hero to the account block.
class _Section extends StatelessWidget {
  const _Section({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final scale = figmaScale(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: kSpacingBase * scale),
        // Unscaled: a hairline is a hairline at every screen size.
        SizedBox(height: 1, child: ColoredBox(color: tokens.ringTrack)),
        SizedBox(height: kSpacingSection * scale),
        child,
      ],
    );
  }
}

/// The hero: a grey progress ring around your newest capture, your handle, and
/// how far the nearest milestone is.
///
/// The ring is a PROGRESS ring and so takes the progress tone
/// ([GreyscaleTokens.ringFillInner], the same grey Home fills with). White is
/// kept for a milestone already finished — the full rings on the Milestones
/// page — so the two can never be confused at a glance.
///
/// The centre is the newest photo across ALL tasks, which means it changes
/// itself as captures happen; before there is one it is your initial. The ring
/// works from the first day either way.
/// The hero's photo, as the thing a tap on it opens the picker from.
const Key kProfileHeroPhotoKey = Key('profile-hero-photo');

class _HeroEmblem extends ConsumerWidget {
  const _HeroEmblem();

  /// Ø128, with the photo at the share it was measured at on the 132 ring:
  /// a 104 photo becomes ≈100.8 here, ≈80% of the outer diameter, which is
  /// what stops the ring reading as a thick frame.
  ///
  /// The stroke is the app's one ring weight rather than this ring's own
  /// share. It grows INWARD — the painter insets by half the stroke — so the
  /// outer diameter and the photo are where they were.
  static const double _ring = _kEmblemSize;
  static const double _photo = _ring * 104 / 132;

  /// The first letter of the display name, or failing that the handle.
  /// Empty when there is neither, and then the ring simply stands alone.
  static String initialOf(Profile? profile) {
    for (final source in [profile?.displayName, profile?.username]) {
      final trimmed = (source ?? '').trim();
      if (trimmed.isNotEmpty) return trimmed.substring(0, 1).toUpperCase();
    }
    return '';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);

    final next = ref.watch(nextMilestoneProvider);
    final profile = ref.watch(currentProfileProvider).value;
    // photosRecent orders by timestamp descending, so the head of this list is
    // the newest capture across every task.
    final galleryAsync = ref.watch(galleryPreviewProvider);
    final recent = galleryAsync.value ?? const <Photo>[];
    final newest = recent.isEmpty ? null : recent.first;
    // The photo chosen for the profile, when there is one; the newest
    // capture otherwise.
    final chosen = profile?.photoUrl;
    final shownUrl = chosen ?? newest?.photoUrl;
    // Until the newest photo is known, the disc is a fixed, quiet surface —
    // the same size and tone as the photo's own placeholder — never the
    // initial, which is an answer ("there is no photo") the frame does not
    // yet have. A chosen photo is known the moment the profile is.
    final heroKnown = chosen != null || galleryAsync.hasValue;
    // Only someone with a profile to put it on can choose one.
    final canChoose = (profile?.username ?? '').isNotEmpty &&
        ref.watch(profilePhotoChooserProvider) != null;

    return Column(
      children: [
        GestureDetector(
          key: kProfileHeroPhotoKey,
          behavior: HitTestBehavior.opaque,
          onTap: canChoose ? () => showProfilePhotoSheet(context, ref) : null,
          child: ProgressRing(
          size: _ring * scale,
          stroke: ringStroke(scale),
          // An empty grey track when there is nothing to climb; otherwise
          // the real fraction: see [shownProgress].
          progress: shownProgress(next?.progress ?? 0),
          center: SizedBox(
            width: _photo * scale,
            height: _photo * scale,
            child: !heroKnown
                ? ClipOval(child: ColoredBox(color: tokens.surface))
                : shownUrl == null
                ? Center(
                    child: Text(
                      initialOf(profile),
                      style: theme.textTheme.displayLarge?.copyWith(
                        fontSize: 44 * scale,
                        fontWeight: FontWeight.w700,
                        color: tokens.textPrimary,
                      ),
                    ),
                  )
                : ClipOval(
                    child: SondrPhoto(
                      url: shownUrl,
                      saturation: _kPhotoSaturation,
                      tint: _kPhotoTint,
                      placeholder: (_) => ColoredBox(color: tokens.surface),
                      error: (_) => ColoredBox(color: tokens.surface),
                    ),
                  ),
          ),
          ),
        ),
      ],
    );
  }
}

/// The handle and the line under it, as ONE block.
///
/// They are a pair: a name and what the name is doing. The gap between them
/// is 4 — tighter than anything else on the page, which is the whole point of
/// a pair — and the flexible air sits OUTSIDE the pair, above the handle and
/// below the line. Air between them is what made the subtitle read as a
/// separate thing that happened to be nearby.
class _HeroCaption extends ConsumerWidget {
  const _HeroCaption();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);

    final next = ref.watch(nextMilestoneProvider);
    final handle = ref.watch(currentProfileProvider).value?.username ?? '';
    final quiet = theme.textTheme.bodyMedium?.copyWith(
      fontSize: 13 * scale,
      color: tokens.textSecondary,
    );

    return Column(
      children: [
        // The person, at the top of their own page at last. Omitted rather
        // than faked when there is no handle yet — the account block below
        // still offers to set one.
        if (handle.isNotEmpty) ...[
          Text(
            // No "@". This is your own page — the handle is your name here,
            // not a mention of you, the same reading the friends list takes.
            handle,
            style: theme.textTheme.titleLarge?.copyWith(
              fontSize: 20 * scale,
              fontWeight: FontWeight.w700,
              color: tokens.textPrimary,
            ),
          ),
          SizedBox(height: _kHandleToSubline * scale),
        ],
        // The FIGURE is what you read; the sentence around it is the frame.
        // One Text, so the two sit on one baseline.
        Text.rich(
          TextSpan(
            children: next == null
                ? [TextSpan(text: 'No task in progress.', style: quiet)]
                : [
                    TextSpan(
                      // The figure, in the page's own tone — now with the
                      // minutes, because an hour is a long time to be told
                      // the same number.
                      text: remainingLabel(next.secondsRemaining),
                      style: quiet?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                    TextSpan(text: ' to your next milestone', style: quiet),
                  ],
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

/// Three figures across the page — lifetime hours, current streak, milestones
/// reached. Brightness, not colour, carries the emphasis.
///
/// No box and nothing drawn between them: equal thirds of the page's width is
/// air enough to read as three figures rather than one, which is the job a
/// rule would otherwise do (DESIGN.md).
class _EffortSummary extends StatelessWidget {
  const _EffortSummary({
    required this.lifetime,
    required this.streak,
    required this.milestones,
  });

  final Duration lifetime;
  final int streak;
  final int milestones;

  @override
  Widget build(BuildContext context) {
    // FLOORED, not rounded. 19h 59m is 19 hours done, and a figure that
    // claims the twentieth before it is logged is the one figure on this
    // page the owner can check against the clock.
    final hours = lifetime.inHours;

    return Row(
      children: [
        Expanded(
          child: _Stat(value: '$hours', label: hours == 1 ? 'hour' : 'hours'),
        ),
        Expanded(child: _Stat(value: '$streak', label: 'day streak')),
        Expanded(
          child: _Stat(
            value: '$milestones',
            label: milestones == 1 ? 'milestone' : 'milestones',
          ),
        ),
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label});
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: theme.textTheme.titleLarge?.copyWith(
            fontSize: _kStatFigureSize * scale,
            fontWeight: FontWeight.w700,
            color: tokens.textPrimary,
          ),
        ),
        SizedBox(height: _kStatGap * scale),
        Text(
          label,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontSize: _kStatLabelSize * scale,
            color: tokens.textTertiary,
          ),
        ),
      ],
    );
  }
}

/// The way into the Friends hub: the word, and what is waiting there.
///
/// A borderless row, not a filled card. A rounded fill reads as a button, and
/// a chevron is a second vocabulary for something a row already says by being
/// tappable (DESIGN.md).
class _FriendsRow extends ConsumerWidget {
  const _FriendsRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);
    final count = ref.watch(friendCountProvider);
    final pending = ref.watch(incomingRequestsProvider).length;

    final metadata = theme.textTheme.bodyMedium?.copyWith(
      fontSize: _kCountSize * scale,
      fontWeight: FontWeight.w700,
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        // Friends and handles live on a permanent account.
        if (!requireAccount(
          context,
          ref,
          message:
              'Create an account to pick a handle and add friends. Your '
              'friends and progress stay safe if you change phones.',
        )) {
          return;
        }
        Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => const FriendsScreen()));
      },
      child: Row(
        children: [
          Text(
            'Friends',
            style: theme.textTheme.bodyMedium?.copyWith(
              fontSize: _kHeadingSize * scale,
              fontWeight: FontWeight.w700,
              color: tokens.textPrimary,
            ),
          ),
          const Spacer(),
          // A waiting request is the one thing here worth being told, so it
          // is at full tone — as text, not as a filled pill.
          if (pending > 0) ...[
            Text(
              '$pending new',
              style: metadata?.copyWith(color: tokens.textPrimary),
            ),
            SizedBox(width: kSpacingBase * scale),
          ],
          // A count of zero tells the reader nothing and costs a number.
          if (count > 0)
            Text('$count', style: metadata?.copyWith(color: tokens.textTertiary)),
        ],
      ),
    );
  }
}

/// The way into the Milestones page: the word, the count, and a strip of the
/// crossed milestones beneath it — one photo per milestone, the most recently
/// crossed first.
///
/// Borderless like Friends. The heading opens the page on its default lens —
/// the row is always here, so the Photos lens is one tab away once you
/// arrive. A photo in the strip opens the viewer on that photo, with the
/// rest of its stretch a swipe away.
///
/// The COUNT is [milestonesReachedProvider], the same figure the totals above
/// show. It used to be the number of saved collages, which is a different
/// thing: a collage is written when a milestone is crossed with photos in its
/// band, so a milestone reached with nothing captured, or crossed before the
/// auto-compose existed, had no collage and went uncounted. The strip is
/// [milestoneStripProvider], one entry per crossed milestone that has a photo
/// to show; a milestone with none is counted and not pictured.
class _MilestonesRow extends ConsumerWidget {
  const _MilestonesRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);

    final n = ref.watch(milestonesReachedProvider);
    final strip = ref.watch(milestoneStripProvider).value ??
        const <MilestoneStripEntry>[];
    // Decode what the strip shows and what each of its stretches would show,
    // now, while Profile is on screen: the detail then paints from memory.
    if (strip.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        precachePhotos(context, [
          for (final e in strip) ?e.detail.collage?.thumbUrl,
          for (final e in strip) ?e.detail.collage?.coverUrl,
          for (final e in strip)
            for (final p in e.detail.photos) p.photoUrl,
        ]);
      });
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => const YourWorkScreen())),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Gutter(
            child: Row(
              children: [
                Text(
                  'Milestones',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: _kHeadingSize * scale,
                    fontWeight: FontWeight.w700,
                    color: tokens.textPrimary,
                  ),
                ),
                const Spacer(),
                if (n > 0)
                  Text(
                    '$n',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: _kCountSize * scale,
                      fontWeight: FontWeight.w700,
                      color: tokens.textTertiary,
                    ),
                  ),
              ],
            ),
          ),
          if (strip.isNotEmpty) ...[
            SizedBox(height: _kHeadingToPhotos * scale),
            // Full-bleed: the viewport is the screen, and the margin is the
            // scroller's own padding — so the first tile still starts on the
            // margin, and the last can be dragged to it instead of stopping
            // short of the edge.
            //
            // The strip's own drag from its first tile to its last, so a
            // sideways drag begun here never changes the tab.
            OwnsSidewaysDrag(child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const ClampingScrollPhysics(),
              padding: EdgeInsets.symmetric(horizontal: _kGutter * scale),
              child: Row(
                children: [
                  for (var i = 0; i < strip.length; i++) ...[
                    if (i > 0) SizedBox(width: _kStripGap * scale),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      // The cover itself, large, with the stretch's photos
                      // a swipe away. The heading still opens the
                      // Milestones page.
                      onTap: () {
                        final e = strip[i];
                        showPhotoViewer(
                          context,
                          photos: bandViewerSet(e.detail),
                          index: 0,
                          cover: MilestoneCoverEntry(
                            taskName: e.task.name,
                            milestoneHours: e.bandHours,
                            coverUrl: e.detail.collage?.coverUrl,
                            photoUrls: [for (final p in e.detail.photos) p.photoUrl],
                          ),
                        );
                      },
                      child: _MilestoneThumb(entry: strip[i]),
                    ),
                  ],
                ],
              ),
            )),
          ],
        ],
      ),
    );
  }
}

/// Tasks-in-progress: one grey ring per active task, filling toward its next
/// 20-hour mark with that mark's figure in the middle.
///
/// ONE row, scrolling sideways — a few rings visible and the rest a swipe
/// away. Listing every task down the page instead is what turned this section
/// into the bulk of a long scroll; the section's job is "what am I on", which
/// a row answers and a grid buries.
class _TasksInProgress extends StatelessWidget {
  const _TasksInProgress({required this.tasks});

  final List<Task> tasks;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Gutter(
          child: Row(
            children: [
              Text(
                'In progress',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: _kHeadingSize * scale,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              // A bare number, like the counts on the Friends and Milestones
              // rows above it. The same set the row scrolls through: tasks
              // not archived.
              if (tasks.isNotEmpty)
                Text(
                  '${tasks.length}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: _kCountSize * scale,
                    fontWeight: FontWeight.w700,
                    color: tokens.textTertiary,
                  ),
                ),
            ],
          ),
        ),
        SizedBox(height: _kHeadingToRings * scale),
        if (tasks.isEmpty)
          _Gutter(
            child: Text(
              'Start a task on the timer to see it climb here.',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 13 * scale,
                color: tokens.textSecondary,
              ),
            ),
          )
        else
          // EVERY task, scrolling sideways. About four fit and the fifth
          // peeks, so the row says it has more without having to grow; the
          // count beside the heading says how many more.
          //
          // A scroll view around a Row rather than a ListView: a ListView
          // needs its cross-axis extent declared, and the declared number was
          // a fraction under what the name's line actually measures, which
          // clipped it and reported an overflow. This takes its height from
          // the tiles, so the row is one tile tall whatever the count —
          // fixed, and measurable.
          //
          // The row's own drag whether or not there are enough rings to
          // scroll: a sideways drag begun here never changes the tab.
          OwnsSidewaysDrag(child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const ClampingScrollPhysics(),
            padding: EdgeInsets.symmetric(horizontal: _kGutter * scale),
            child: Row(
              children: [
                for (var i = 0; i < tasks.length; i++) ...[
                  if (i > 0) SizedBox(width: _kRingGap * scale),
                  _TaskTile(task: tasks[i]),
                ],
              ],
            ),
          )),
      ],
    );
  }
}

class _TaskTile extends StatelessWidget {
  const _TaskTile({required this.task});
  final Task task;

  /// The Milestones page's own task ring — Ø56 at the shared thin stroke (see
  /// DoneRing in milestone_edit.dart), so a ring is the same size and the
  /// same weight on both screens. The TONE is not shared: this one is
  /// progress, so it stays grey, and white remains a milestone reached.
  static const double ringSize = kProfileRingTileSize;
  static const double labelGap = kProfileRingLabelGap;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);

    // The figure inside the ring is the bright one; the name under it is
    // supporting — the same relationship every other figure-and-label pair on
    // this page has.
    final figureStyle = theme.textTheme.bodyMedium?.copyWith(
      fontSize: 12 * scale,
      fontWeight: FontWeight.w700,
      color: tokens.textPrimary,
    );
    final nameStyle = profileRingLabelStyle(context);

    // Tapped: "Your work", with this task chosen.
    return GestureDetector(
      key: ValueKey('profile-task-${task.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => YourWorkScreen(initialTaskId: task.id),
        ),
      ),
      child: SizedBox(
      width: _kRingTileWidth * scale,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Center(
            child: ProgressRing(
              size: ringSize * scale,
              // The app's one ring weight, not a fraction of this ring's
              // diameter — see [kRingStroke].
              stroke: ringStroke(scale),
              // Progress through the CURRENT 20h block, so the ring keeps
              // climbing toward the next milestone rather than pinning full,
              // drawn as the real fraction.
              progress: shownProgress(task.milestoneProgress),
              // The task's own hours, floored — "19h" until 20h is crossed,
              // "23h" after — while the ring fills through the current band.
              center: Text(
                '${task.wholeHours}h',
                style: figureStyle,
              ),
            ),
          ),
          SizedBox(height: labelGap * scale),
          Text(
            task.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: nameStyle,
          ),
        ],
      ),
      ),
    );
  }
}

/// One milestone in the strip — its collage alone in the strip's fixed
/// square: the thumbnail it was shared with, else its collage drawn, with
/// the near-raw tint a rendered thumbnail takes like any strip photo.
class _MilestoneThumb extends StatelessWidget {
  const _MilestoneThumb({required this.entry});

  final MilestoneStripEntry entry;

  @override
  Widget build(BuildContext context) => ProfileStripTile(
    child: MilestoneCollageThumb(
      photoUrls: [for (final p in entry.detail.photos) p.photoUrl],
      thumbUrl: entry.detail.collage?.thumbUrl,
      saturation: kProfilePhotoSaturation,
      tint: kProfilePhotoTint,
    ),
  );
}
