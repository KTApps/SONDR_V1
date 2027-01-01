import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend.dart';
import '../../core/theme/greyscale_tokens.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/figma_scale.dart';
import '../../shared/cached_photo.dart';
import '../../shared/ring/progress_ring.dart';
import '../../shared/ring/ring_metrics.dart';
import '../../shared/blur_sheet.dart';
import '../../shared/sondr_error.dart';
import '../../shared/sondr_notice.dart';
import '../../shared/sondr_prompt.dart';
import '../auth/guest_prompts.dart';
import '../feed/models/post.dart';
import '../feed/posts_repository.dart';
import '../feed/single_post_screen.dart';
import '../friends/friends_repository.dart';
import '../friends/models/friendship.dart';
import '../photos/your_work_screen.dart';
import '../shell/main_shell.dart';
import '../reports/report.dart';
import '../reports/report_flow.dart';
import 'friend_status.dart';
import 'friend_work.dart';
import 'profile_action_bar.dart';
import 'profile_actions.dart';
import 'profile_metrics.dart';
import 'public_profile.dart';

/// Someone else's profile: the same page as my own, about them.
///
/// What it can show is what the rules allow. A stranger — and anyone who has
/// blocked me, which must look exactly the same — sees their initial, their
/// handle, their hours, and an invitation to add each other. A friend sees
/// their newest shared milestone photo in the ring, how long we have been
/// friends, their hours, how many milestones and finished tasks they have
/// shared, and then their shared work — the same grid my own Profile
/// draws, month by month.
///
/// Milestones, finished and the grid all mean what they have SHARED. Their
/// real counts are their own business; a profile can only honestly show
/// what they chose to put in front of people, and that is a post. So the
/// whole page under the figures is built from the posts I can already
/// read: no friends list, no filter, and no More — this is not my page.
class OtherProfileScreen extends ConsumerStatefulWidget {
  const OtherProfileScreen({
    super.key,
    required this.uid,
    this.handle = '',
    this.displayName = '',
  });

  final String uid;

  /// What the entry point already knew about them — a post's byline, a
  /// friendship's denormalised identity, a search result. Shown until (and
  /// unless) their published profile says otherwise, so a profile whose
  /// owner has published nothing is still somebody.
  final String handle;
  final String displayName;

  @override
  ConsumerState<OtherProfileScreen> createState() => _OtherProfileScreenState();
}

/// Their profile, pushed. My own page is a tab, not a push — so a row for
/// me (in their friends list, or a byline on my own post) switches to it
/// rather than opening a second copy of it.
void openProfile(
  BuildContext context,
  WidgetRef ref,
  String uid, {
  String handle = '',
  String displayName = '',
}) {
  if (uid.isEmpty) return;
  if (uid == ref.read(currentUidProvider)) {
    ref.read(selectedTabProvider.notifier).set(kProfileTabIndex);
    Navigator.of(context).popUntil((route) => route.isFirst);
    return;
  }
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => OtherProfileScreen(
        uid: uid,
        handle: handle,
        displayName: displayName,
      ),
    ),
  );
}

/// Home · Feed · Profile.
const int kProfileTabIndex = 2;

class _OtherProfileScreenState extends ConsumerState<OtherProfileScreen> {
  String? _notice;

  /// Whether the line is a thank-you rather than a failure.
  bool _noticeIsQuiet = false;
  bool _busy = false;

  /// What the page shows while the write is in flight.
  ///
  /// Add and Accept answer at once — the slot empties, the line reads
  /// Requested or Friends — rather than waiting for the friendship to come
  /// back down the stream. Cleared when the stream catches up, and put
  /// back by the failure handler if it never does.
  FriendStatus? _pending;

  void _say(String message) {
    if (mounted) {
      setState(() {
        _notice = message;
        _noticeIsQuiet = false;
      });
    }
  }

  Future<void> _run(Future<void> Function(ProfileActions acts) action) async {
    final acts = ref.read(profileActionsProvider);
    if (acts == null) {
      _say('Sign in to add friends.');
      return;
    }
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await action(acts);
    } on FriendException catch (e) {
      // Including the one a block raises, whose wording is identical to a
      // handle that does not exist. The optimistic answer goes back.
      _pending = null;
      _say(e.message);
    } catch (e) {
      debugPrint('SONDR profile action error: ${e.runtimeType}');
      _pending = null;
      _say('Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final scale = figmaScale(context);
    final myUid = ref.watch(currentUidProvider) ?? '';
    final friendships =
        ref.watch(friendshipsProvider).value ?? const <Friendship>[];
    final settled = friendStatusOf(
      myUid: myUid,
      theirUid: widget.uid,
      friendships: friendships,
      blockedUids: ref.watch(blockedUidsProvider),
    );
    // The optimistic answer, until the friendship itself says the same.
    if (_pending != null && _pending == settled) _pending = null;
    final status = _pending ?? settled;
    final sees = friendStatusSeesContent(status);

    final publicAsync = ref.watch(publicProfileProvider(widget.uid));
    final postsAsync = ref.watch(profilePostsProvider(widget.uid));
    // Asked only of a friend: it is my half of the mirror, and there is
    // none for anyone else.
    final sinceAsync = sees ? ref.watch(friendSinceProvider(widget.uid)) : null;

    // One gate for the page: nothing is painted until everything it would
    // paint is known, so no section arrives a frame after the rest.
    final ready = publicAsync.hasValue &&
        (!sees || (postsAsync.hasValue && (sinceAsync?.hasValue ?? true)));
    if (!ready) return Scaffold(backgroundColor: tokens.background);

    // Published first, then what the entry point handed us, then our
    // friendship's own copy. Only a page that was told nothing by anyone
    // has to say "Someone".
    final published = publicAsync.value;
    final them = profileIdentity(
      uid: widget.uid,
      published: published,
      handle: widget.handle,
      displayName: widget.displayName,
      fromFriendship: friendshipWith(
        myUid: myUid,
        theirUid: widget.uid,
        friendships: friendships,
      )?.profiles[widget.uid],
    );
    final posts = sees ? (postsAsync.value ?? const <Post>[]) : const <Post>[];
    final milestones = [
      for (final p in posts)
        if (p is MilestonePost && p is! FinishedPost) p,
    ];
    final figures = friendFigures(posts);
    final months = friendMonths(posts);
    final since = sees ? friendsSinceLabel(sinceAsync?.value) : null;

    // The first screenful of the grid, decoded while the page is up.
    final first = <String>[
      for (final m in months)
        for (final t in m.tiles)
          if (t is FriendPhotoTile)
            t.photo.url
          else if (t.post.photos.isNotEmpty)
            t.post.photos.first.url,
    ].take(12).toList();
    if (first.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) precachePhotos(context, first);
      });
    }

    final gutter = kProfileGutter * scale;

    return Scaffold(
      // The bar sits where the tab bar sits, and takes the same space out
      // of the page, so the grid runs to its top edge exactly as Profile's
      // own content runs to the tab bar's.
      bottomNavigationBar: ProfileActionBar(
        slots: [
          // The friendship, as something to DO. Add and Accept act on the
          // tap; Remove asks first, as it did before it came down here.
          switch (friendActionLabel(status)) {
            final String label => ProfileBarSlot(
              label: label,
              onTap: _busy
                  ? null
                  : () => status == FriendStatus.accepted
                        ? _remove(them, friendships, myUid)
                        : _act(status, them, friendships, myUid),
            ),
            _ => null,
          },
          ProfileBarSlot(
            label: 'Back',
            onTap: () => Navigator.of(context).maybePop(),
          ),
          if (status == FriendStatus.blockedByMe)
            null
          else
            ProfileBarSlot(
              label: 'Block',
              onTap: _busy ? null : () => _blockOrReport(them, myUid),
            ),
        ],
      ),
      body: SafeArea(
        child: CustomScrollView(
          key: kOtherProfileScrollKey,
          physics: const ClampingScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // My own Profile's hero, gap for gap: top-anchored, and
                  // every gap fixed.
                  SizedBox(height: kProfileTopMargin * scale),
                  ProfileGutter(
                    child: _Emblem(
                      them: them,
                      // Their chosen photo, for everyone; without one, a
                      // friend sees their newest milestone photo and a
                      // stranger the initial.
                      photoUrl: them.photoUrl ??
                          (sees ? _ringPhoto(milestones) : null),
                      fill: sees,
                    ),
                  ),
                  SizedBox(height: kProfileHeroGapMin * scale),
                  ProfileGutter(
                    child: _HeroCaption(
                      them: them,
                      status: status,
                      since: since,
                      busy: _busy,
                      onAct: () => _act(status, them, friendships, myUid),
                    ),
                  ),
                  SizedBox(height: kProfileHeroGapMin * scale),
                  // Hours are the published copy's alone: a handle from a
                  // byline says nothing about how long they have worked,
                  // and 0 would be a claim.
                  if (published != null || sees) ...[
                    ProfileGutter(
                      child: _Stats(
                        hours: published?.wholeHours,
                        milestones: sees ? figures.milestones : null,
                        finished: sees ? figures.finished : null,
                        capped: posts.length >= kProfilePostsLimit,
                      ),
                    ),
                  ],
                  if (!sees) ...[
                    SizedBox(height: kSpacingBase * scale),
                    ProfileGutter(
                      child: Text(
                        'Add each other as friends to see posts and '
                        'milestones.',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(
                              fontSize: 13 * scale,
                              color: tokens.textSecondary,
                            ),
                      ),
                    ),
                  ],
                  if (_notice != null) ...[
                    SizedBox(height: kSpacingBase * scale),
                    ProfileGutter(
                      // A thank-you is not an error, and the page has one
                      // tone for each: the quiet grey for "we have it",
                      // the error style for "we haven't".
                      child: _noticeIsQuiet
                          ? SondrNotice(_notice!, textAlign: TextAlign.center)
                          : SondrError(_notice!, textAlign: TextAlign.center),
                    ),
                  ],
                  if (sees) ...[
                    SizedBox(height: kProfileBreak * scale),
                    // Inside the gutter, like the rule on my own Profile.
                    const ProfileGutter(child: ProfileHairline()),
                    SizedBox(height: kProfileUnderHairline * scale),
                    if (months.isEmpty)
                      ProfileGutter(
                        child: Text(
                          kNothingShared,
                          key: kOtherProfileEmptyKey,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                fontSize: 13 * scale,
                                color: tokens.textSecondary,
                              ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
            if (sees && months.isNotEmpty)
              SliverList.builder(
                key: kOtherProfileGridKey,
                itemCount: months.length,
                itemBuilder: (context, i) => _FriendMonthBlock(
                  month: months[i],
                  gutter: gutter,
                  last: i == months.length - 1,
                ),
              ),
            // The last row ends above the bar where Profile's own content
            // ends above the tab bar.
            SliverToBoxAdapter(child: SizedBox(height: kSpacingBase * scale)),
          ],
        ),
      ),
    );
  }

  /// The status action, for the three states that do something.
  void _act(
    FriendStatus status,
    PublicProfile them,
    List<Friendship> friendships,
    String myUid,
  ) {
    switch (status) {
      case FriendStatus.none:
        // Friends and handles live on a permanent account.
        if (!requireAccount(
          context,
          ref,
          message:
              'Create an account to add friends. Your friends and progress '
              'stay safe if you change phones.',
        )) {
          return;
        }
        // By uid. The handle rides along for the wording and for the
        // pending row to print; it is not what this is addressed to, and a
        // profile whose owner has published nothing still adds.
        //
        // The page answers at once: the slot empties and the line reads
        // Requested, rather than waiting for the friendship to come back
        // down the stream.
        setState(() => _pending = FriendStatus.requested);
        _run((acts) => acts.addFriend(widget.uid, handle: them.handle));
      case FriendStatus.incoming:
        final f = friendshipWith(
          myUid: myUid,
          theirUid: widget.uid,
          friendships: friendships,
        );
        if (f == null) return;
        setState(() => _pending = FriendStatus.accepted);
        _run((acts) => acts.acceptRequest(f.id));
      case FriendStatus.blockedByMe:
        _run((acts) => acts.unblock(widget.uid));
      case FriendStatus.requested:
      case FriendStatus.accepted:
        break;
    }
  }

  Future<void> _remove(
    PublicProfile them,
    List<Friendship> friendships,
    String myUid,
  ) async {
    final f = friendshipWith(
      myUid: myUid,
      theirUid: widget.uid,
      friendships: friendships,
    );
    if (f == null) return;
    final yes = await showSondrConfirm(
      context,
      title: removeFriendTitle(them.handle),
      body: removeFriendBody(them.handle),
      confirmLabel: 'Remove',
    );
    if (!yes || !mounted) return;
    await _run((acts) => acts.removeFriend(f.id));
  }

  /// The bar's right slot: reporting and blocking are both "this person
  /// is a problem", and asking which keeps the bar at three slots.
  ///
  /// The sheet is the confirms' own card, in the middle of the screen —
  /// never under the slot that opened it, so a second tap cannot pick
  /// anything.
  Future<void> _blockOrReport(PublicProfile them, String myUid) async {
    // ONE sheet for the whole flow. Report and Block each lead somewhere,
    // and that somewhere cross-fades in place: the blur never lifts
    // between two halves of one question, and a second one is never
    // stacked over the first.
    String? choice;
    await showBlurSheet(context, (handle) {
      // No title. The slot was tapped on THEIR page, with their handle in
      // the hero above it — repeating it said nothing and made the two
      // answers read as a subheading of their name.
      return BlurView(
        items: [
          BlurItem(
            label: 'Report',
            onTap: () async {
              choice = 'report';
              await _reportThem(them, within: handle);
            },
          ),
          BlurItem(
            label: 'Block',
            onTap: () async {
              choice = 'block';
              await _block(them, myUid, within: handle);
            },
          ),
        ],
      );
    });
    if (!mounted || choice == null) return;
  }

  /// Reporting them, from inside the sheet the slot opened.
  Future<void> _reportThem(
    PublicProfile them, {
    required BlurSheetHandle within,
  }) async {
    final outcome = await reportThing(
      context,
      ref,
      type: ReportTarget.user,
      targetKey: widget.uid,
      targetOwnerUid: widget.uid,
      within: within,
      title: reportTitle(ReportTarget.user, handle: them.handle),
    );
    if (!mounted) return;
    switch (outcome) {
      case ReportOutcome.cancelled:
        break;
      case ReportOutcome.sent:
        // Reporting a person hides nothing — blocking is the thing that
        // does that, and it is a different decision.
        _thanks();
      case ReportOutcome.failed:
        _say(kReportFailed);
    }
  }

  /// The thank-you, in the status line, for a moment.
  void _thanks() {
    if (!mounted) return;
    final token = ++_noticeToken;
    setState(() {
      _notice = kReportThanks;
      _noticeIsQuiet = true;
    });
    Future.delayed(const Duration(milliseconds: 2500), () {
      if (mounted && _noticeToken == token) setState(() => _notice = null);
    });
  }

  /// Which notice is current, so an older one cannot clear a newer.
  int _noticeToken = 0;

  Future<void> _block(
    PublicProfile them,
    String myUid, {
    BlurSheetHandle? within,
  }) async {
    final yes = await showSondrConfirm(
      context,
      title: blockTitle(them.handle),
      body: blockBody(them.handle),
      confirmLabel: 'Block',
      within: within,
    );
    if (!yes || !mounted) return;
    within?.close();
    await _run((acts) => acts.block(
          uid: widget.uid,
          handle: them.handle,
          displayName: them.displayName,
        ));
  }
}

/// The two confirms, named where there is a name to use.
///
/// Both actions sit in the bar, under the thumb that reaches for a tab, so
/// neither acts on a tap: they ask first, in a card in the middle of the
/// screen, nowhere near the slot that opened it. A second tap on the bar
/// lands on the card's scrim.
String removeFriendTitle(String handle) =>
    'Remove ${handle.isEmpty ? 'them' : handle}?';

String removeFriendBody(String handle) =>
    'You\'ll stop seeing each other\'s posts.';

String blockTitle(String handle) =>
    'Block ${handle.isEmpty ? 'them' : handle}?';

String blockBody(String handle) =>
    'They won\'t be able to see your profile or posts.';

/// Who to say this is.
///
/// Their published profile if there is one; otherwise whatever the entry
/// point already held — a post's byline, a search result, a friendship's
/// denormalised identity. Every one of those knew a handle, which is why
/// "Someone" should only ever appear for a page nobody could name.
///
/// The hours are the published copy's alone: a handle from a byline says
/// nothing about how long they have worked, and 0 would be a claim.
PublicProfile profileIdentity({
  required String uid,
  required PublicProfile? published,
  required String handle,
  required String displayName,
  required FriendIdentity? fromFriendship,
}) {
  String first(List<String> candidates) => candidates.firstWhere(
        (c) => c.isNotEmpty,
        orElse: () => '',
      );
  return PublicProfile(
    uid: uid,
    handle: first([
      published?.handle ?? '',
      handle,
      fromFriendship?.username ?? '',
    ]),
    displayName: first([
      published?.displayName ?? '',
      displayName,
      fromFriendship?.displayName ?? '',
    ]),
    hours: published?.hours ?? 0,
    seconds: published?.seconds,
    ringProgress: published?.ringProgress ?? 0,
    photoUrl: published?.photoUrl,
    photoPath: published?.photoPath,
  );
}

/// The newest shared milestone photo, or null when they have shared none.
String? _ringPhoto(List<MilestonePost> milestones) {
  for (final p in milestones) {
    if (p.photos.isNotEmpty) return p.photos.first.url;
  }
  return null;
}

/// The handle, and under it the one thing this page is for: where you
/// stand with them.
///
/// The status sits in the subtitle's slot — the line the personal Profile
/// uses for "Nh to your next milestone" — at the same size, because it
/// answers the same question in the same place: what is going on with this
/// person. Add friend, Accept and Unblock are offers and take the page's
/// full tone; Requested and Friends are states, and a state that looks
/// tappable is a lie.
class _HeroCaption extends StatelessWidget {
  const _HeroCaption({
    required this.them,
    required this.status,
    required this.busy,
    required this.onAct,
    this.since,
  });

  final PublicProfile them;
  final FriendStatus status;

  /// "Friends since November", for a friend whose date is known: it
  /// stands where "Friends" would.
  final String? since;
  final bool busy;
  final VoidCallback onAct;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);
    final actionable = friendStatusIsActionable(status) && !busy;
    final since = status == FriendStatus.accepted ? this.since : null;
    final label = since ?? friendStatusLabel(status);
    final style = since != null
        // Not a state to act on but something true of the two of us: the
        // line my own Profile's milestone sentence is written in.
        ? theme.textTheme.bodyMedium?.copyWith(
            fontSize: 13 * scale,
            fontWeight: FontWeight.w400,
            color: tokens.textSecondary,
          )
        : theme.textTheme.bodyMedium?.copyWith(
            fontSize: 13 * scale,
            // The WEIGHT is the same either way, so a statement does not
            // change size and shift what sits under it. Tone carries it.
            fontWeight: FontWeight.w700,
            color: actionable ? tokens.textPrimary : tokens.textTertiary,
          );

    // A page with nothing to report keeps the line's HEIGHT: the stats,
    // the sections and the grid below them do not move as the state
    // changes under them. An empty Text rather than a measured box, so
    // the space is the line's own and cannot drift from it.
    final Widget line = Text(label, textAlign: TextAlign.center, style: style);

    return Column(
      children: [
        Text(
          // No "@". The handle is their name here, the same reading the
          // friends list and my own page take.
          them.handle.isEmpty ? 'Someone' : them.handle,
          style: theme.textTheme.titleLarge?.copyWith(
            fontSize: 20 * scale,
            fontWeight: FontWeight.w700,
            color: tokens.textPrimary,
          ),
        ),
        SizedBox(height: kProfileHandleToSubline * scale),
        if (!actionable)
          line
        else
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onAct,
            child: line,
          ),
      ],
    );
  }
}

/// The hero: their newest shared milestone photo, or their initial, inside a
/// ring filled toward their next 20-hour mark.
///
/// The fill is computed from the hours they publish — `hours % 20` of the
/// way through the current band — which costs nothing beyond the figure
/// already on the page. A stranger's ring is the bare track: with no photo
/// and nothing shared, a filled ring would be claiming knowledge the page
/// does not have.
class _Emblem extends StatelessWidget {
  const _Emblem({
    required this.them,
    required this.photoUrl,
    required this.fill,
  });

  final PublicProfile them;
  final String? photoUrl;

  /// Whether the ring shows how far through their band they are — a
  /// friend's page does, a stranger's does not.
  final bool fill;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);
    return Center(
      child: ProgressRing(
        size: kProfileEmblemSize * scale,
        stroke: ringStroke(scale),
        // A friend's ring fills the way their own does. A stranger's is
        // the bare track: what they are working on is not a stranger's
        // business, and a ring filled to nothing would be a claim.
        progress: shownProgress(fill ? them.ringProgress : 0),
        center: SizedBox(
          width: kProfileEmblemPhoto * scale,
          height: kProfileEmblemPhoto * scale,
          child: photoUrl == null
              ? Center(
                  child: Text(
                    them.initial,
                    style: theme.textTheme.displayLarge?.copyWith(
                      fontSize: 44 * scale,
                      fontWeight: FontWeight.w700,
                      color: tokens.textPrimary,
                    ),
                  ),
                )
              : ClipOval(
                  child: SondrPhoto(
                    url: photoUrl!,
                    saturation: kProfilePhotoSaturation,
                    tint: kProfilePhotoTint,
                    placeholder: (_) => ColoredBox(color: tokens.surface),
                    error: (_) => ColoredBox(color: tokens.surface),
                  ),
                ),
        ),
      ),
    );
  }
}

/// Their figures: hours always, and — for a friend — how many milestones
/// and finished tasks they have shared. Equal shares of the width, as on
/// my own page.
class _Stats extends StatelessWidget {
  const _Stats({
    required this.hours,
    required this.milestones,
    required this.finished,
    this.capped = false,
  });

  /// Null when they have published nothing — unknown, which is not zero.
  final int? hours;

  /// Null for a stranger, who sees hours alone.
  final int? milestones;
  final int? finished;

  /// Whether the posts behind the two counts hit the read's limit: then a
  /// count is "at least", and says so.
  final bool capped;

  @override
  Widget build(BuildContext context) {
    String n(int v) => capped && v > 0 ? '$v+' : '$v';
    return Row(
      children: [
        if (hours != null)
          Expanded(
            child: ProfileStat(
              value: '$hours',
              label: hours == 1 ? 'hour' : 'hours',
            ),
          ),
        if (milestones != null)
          Expanded(
            child: ProfileStat(
              value: n(milestones!),
              label: milestones == 1 ? 'milestone' : 'milestones',
            ),
          ),
        if (finished != null)
          Expanded(child: ProfileStat(value: n(finished!), label: 'finished')),
      ],
    );
  }
}

const Key kOtherProfileScrollKey = ValueKey('other-profile-scroll');
const Key kOtherProfileGridKey = ValueKey('other-profile-grid');
const Key kOtherProfileEmptyKey = ValueKey('other-profile-empty');

/// A friend who has shared nothing yet.
const String kNothingShared = 'Nothing shared yet.';

/// One month of their shared work: the line, then the tiles — the same
/// grid, the same tiles, as my own Profile. A tile opens its post.
class _FriendMonthBlock extends StatelessWidget {
  const _FriendMonthBlock({
    required this.month,
    required this.gutter,
    required this.last,
  });

  final FriendMonth month;
  final double gutter;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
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
              for (var i = 0; i < month.tiles.length; i++)
                GestureDetector(
                  key: ValueKey('friend-tile-${month.tiles[i].post.id}-$i'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => showSinglePost(context, month.tiles[i].post),
                  child: switch (month.tiles[i]) {
                    FriendPhotoTile(:final photo) => ClipRRect(
                      borderRadius: BorderRadius.circular(kWorkRadius),
                      child: SondrPhoto(
                        url: photo.url,
                        placeholder: (_) => ColoredBox(color: tokens.ringTrack),
                        error: (_) => ColoredBox(color: tokens.ringTrack),
                      ),
                    ),
                    final FriendMomentTile t => WorkMomentTile(
                      photoUrls: [for (final p in t.moment.photos) p.url],
                      framings: [for (final p in t.moment.photos) p.framing],
                      thumbUrl: t.moment.thumbUrl ?? t.moment.coverUrl,
                      ring: t.ring,
                      name: t.moment.taskName,
                      line: t.finished ? kWorkFinishedLine : workHoursLine(t.hours),
                    ),
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }
}
