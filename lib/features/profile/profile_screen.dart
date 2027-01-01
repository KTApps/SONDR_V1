import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend.dart';
import '../../core/theme/greyscale_tokens.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/figma_scale.dart';
import '../../shared/cached_photo.dart';
import '../../shared/ring/progress_ring.dart';
import '../../shared/ring/ring_metrics.dart';
import '../../shared/sondr_action.dart';
import '../../shared/sondr_error.dart';
import '../auth/account_screen.dart';
import '../auth/account_switch.dart';
import '../auth/auth_landing.dart';
import '../auth/handle_screen.dart';
import '../auth/models/profile.dart';
import '../auth/more_sheet.dart';
import '../auth/profile_repository.dart';
import '../debug/position_readout.dart';
import '../photos/models/photo.dart';
import '../photos/photos_repository.dart';
import '../photos/your_work_screen.dart';
import '../shell/main_shell.dart';
import '../tasks/finished.dart';
import 'friends_line.dart';
import 'profile_metrics.dart';
import 'profile_photo.dart';
import 'profile_providers.dart';

// Photo tints — the near-raw whisper the day-detail thumbnails use, so the
// hero's face sits in the same family as every other photo surface.
const double _kPhotoSaturation = kProfilePhotoSaturation;
const Color _kPhotoTint = kProfilePhotoTint;

const double _kGutter = kProfileGutter;
const double _kTopMargin = kProfileTopMargin;
const double _kEmblemSize = kProfileEmblemSize;

/// Handle to subtitle: a PAIR gap, and the tightest number on the page.
const double _kHandleToSubline = kProfileHandleToSubline;
const double _kStatGap = kProfileStatGap;
const double _kBreak = kProfileBreak;

/// The stats' figures and their labels.
const double _kStatFigureSize = kProfileStatFigureSize;
const double _kStatLabelSize = kProfileStatLabelSize;

const Color _kHairline = kProfileHairline;

/// The friends line sits this far under the milestone line, and the
/// figures this far under it. Both gaps are the line's to be tapped on.
const double kProfileSublineToFriends = 6;
const double kProfileFriendsToStats = 18;

/// "More", top right: how far its words sit under the safe area.
const double kProfileMoreTop = 13;
const String kProfileMore = 'More';
const Key kProfileMoreKey = ValueKey('profile-more');
const Key kProfileScrollKey = ValueKey('profile-scroll');
const Key kProfileSetHandleKey = ValueKey('profile-set-handle');

/// What More came back with: a sign-out that could not save the session,
/// a deletion that stopped partway. Shown under the figures, since the
/// word that opened the sheet is in a corner with no room under it.
class ProfileMoreSaid extends Notifier<String?> {
  @override
  String? build() {
    ref.watch(currentUidProvider);
    return null;
  }

  void set(String? said) => state = said;
}

final profileMoreSaidProvider =
    NotifierProvider<ProfileMoreSaid, String?>(ProfileMoreSaid.new);

/// "Your work" used to be a page; it is Profile now. Anything that opened
/// it goes here instead: the task it was narrowed to (or none), the
/// Profile tab, and every page above the shell put away.
void openYourWork(BuildContext context, WidgetRef ref, {String? taskId}) {
  ref.read(workFilterProvider.notifier).set(taskId);
  ref.read(selectedTabProvider.notifier).set(kProfileTab);
  Navigator.of(context).popUntil((route) => route.isFirst);
}

/// Home · Posts · Profile.
const int kProfileTab = 2;

/// The Profile tab: who you are, then your work.
///
/// One hero emblem — a grey progress ring with your newest capture at its
/// centre — then the handle, how far the next milestone is, your friends,
/// and three figures. Under a hairline, everything you have made: every
/// photo, milestone and finished task as one grid, month by month, newest
/// first. The page that used to hold that ("Your work") is this page.
///
/// More is a word in the top corner. A guest's account block sits under
/// the figures, above their work, where it cannot be missed.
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
    final milestones = ref.watch(milestonesReachedProvider);
    final finished = ref.watch(finishedCountProvider);
    final guest = ref.watch(isGuestProvider);
    final scale = figmaScale(context);
    final gutter = _kGutter * scale;

    final profile = ref.watch(currentProfileProvider);
    final handle = profile.value?.username ?? '';
    final said = ref.watch(profileMoreSaidProvider);

    return Scaffold(
      // No AppBar — the redundant "Profile" title is removed (matches Feed).
      // The readout is a QA overlay and a no-op in any normal build; see
      // PositionReadout.
      body: PositionReadout(
        title: 'PROFILE',
        targets: () => [
          ReadoutTarget('more     ', probeText(kProfileMore)),
          ReadoutTarget('emblem   ', probeType('ProgressRing')),
          if (handle.isNotEmpty) ReadoutTarget('handle   ', probeText(handle)),
          ReadoutTarget('subtitle ', probeText('milestone')),
          ReadoutTarget('friends  ', probeType('FriendsLine')),
          ReadoutTarget('figures  ', probeType('_EffortSummary')),
          ReadoutTarget('hairline ', probeHairline()),
          ReadoutTarget('filter   ', probeType('WorkFilterBar')),
          ReadoutTarget('month    ', probeType('WorkMonthLine')),
          ReadoutTarget('tiles    ', probeType('WorkTileGrid')),
        ],
        child: SafeArea(
          child: CustomScrollView(
            key: kProfileScrollKey,
            // Clamping, not bouncing: on iOS a bounce at the top of a page
            // this deliberately composed reads as slack.
            physics: const ClampingScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // The top margin, with More in its corner. Every gap
                    // from here down is fixed: nothing on this page
                    // stretches to fill a screen.
                    SizedBox(
                      height: _kTopMargin * scale,
                      child: OverflowBox(
                        alignment: Alignment.topRight,
                        minHeight: 0,
                        maxHeight: double.infinity,
                        child: _More(signedIn: !guest),
                      ),
                    ),
                    const _Gutter(child: _HeroEmblem()),
                    SizedBox(height: kProfileHeroGapMin * scale),
                    const _Gutter(child: _HeroCaption()),
                    _Gutter(
                      child: FriendsLine(
                        padding: EdgeInsets.only(
                          top: kProfileSublineToFriends * scale,
                          bottom: kProfileFriendsToStats * scale,
                        ),
                      ),
                    ),
                    _Gutter(
                      child: _EffortSummary(
                        lifetime: lifetime,
                        milestones: milestones,
                        finished: finished,
                      ),
                    ),
                    if (said != null) ...[
                      SizedBox(height: kSpacingBase * scale),
                      _Gutter(
                        child: SondrError(said, textAlign: TextAlign.center),
                      ),
                    ],
                    // A GUEST's account block: directly under the figures,
                    // above their work. It used to be the foot of the page,
                    // with a line pinned over the first screen to say it was
                    // down there.
                    if (guest) ...[
                      SizedBox(height: _kBreak * scale),
                      const _Gutter(child: _Hairline()),
                      SizedBox(height: kSpacingSection * scale),
                      const _Gutter(child: AccountBody(more: false)),
                    ] else if (profile.hasValue && handle.isEmpty) ...[
                      // Signed in with no handle yet: the one way to the
                      // handle screen. Gone the moment there is one.
                      SizedBox(height: kSpacingPair * scale),
                      Center(
                        child: SondrAction(
                          key: kProfileSetHandleKey,
                          label: 'Set your handle',
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              // Not a sign-in: an account that is already
                              // here, naming itself. It comes back here.
                              builder: (_) =>
                                  const HandleScreen(landing: AuthLanding.back),
                            ),
                          ),
                        ),
                      ),
                    ],
                    SizedBox(height: _kBreak * scale),
                    const _Gutter(child: _Hairline()),
                  ],
                ),
              ),
              // Your work: the control, then the months.
              WorkStory(gutter: gutter),
              // The last row ends clear of the tab bar.
              SliverToBoxAdapter(
                child: SizedBox(height: kSpacingSection * scale),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "More", in the top corner: settings, the account, sign out — what the
/// word at the foot of the page used to open, and nothing else.
class _More extends ConsumerStatefulWidget {
  const _More({required this.signedIn});

  final bool signedIn;

  @override
  ConsumerState<_More> createState() => _MoreState();
}

class _MoreState extends ConsumerState<_More> {
  bool _busy = false;

  Future<void> _open() async {
    if (_busy) return;
    final said = ref.read(profileMoreSaidProvider.notifier);
    setState(() => _busy = true);
    said.set(null);
    final line = await showMoreSheet(context, ref, signedIn: widget.signedIn);
    // The sheet may have signed this account out, and taken this page
    // with it: the line is the new page's to show, so it goes through the
    // notifier taken before the sheet opened.
    try {
      said.set(line);
    } catch (_) {
      // The scope itself has gone: nobody is left to tell.
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final scale = figmaScale(context);
    return GestureDetector(
      key: kProfileMoreKey,
      behavior: HitTestBehavior.opaque,
      onTap: _open,
      child: Padding(
        // The padding is the tap target; the words sit on the gutter.
        padding: EdgeInsets.fromLTRB(
          16,
          kProfileMoreTop * scale,
          _kGutter * scale,
          14,
        ),
        child: Text(
          kProfileMore,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            fontSize: 13 * scale,
            color: tokens.textSecondary,
          ),
        ),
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

/// Three figures across the page — lifetime hours, milestones reached,
/// tasks finished. Brightness, not colour, carries the emphasis.
///
/// No box and nothing drawn between them: equal thirds of the page's width is
/// air enough to read as three figures rather than one, which is the job a
/// rule would otherwise do (DESIGN.md).
class _EffortSummary extends StatelessWidget {
  const _EffortSummary({
    required this.lifetime,
    required this.milestones,
    required this.finished,
  });

  final Duration lifetime;
  final int milestones;
  final int finished;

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
        Expanded(
          child: _Stat(
            value: '$milestones',
            label: milestones == 1 ? 'milestone' : 'milestones',
          ),
        ),
        Expanded(child: _Stat(value: '$finished', label: 'finished')),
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

