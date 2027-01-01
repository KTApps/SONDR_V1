import 'feed_days.dart';
import 'widgets/post_card_chrome.dart';
import 'package:flutter/material.dart';

import '../../core/theme/spacing.dart';
import '../../core/utils/figma_scale.dart';
import '../profile/profile_action_bar.dart';
import 'models/post.dart';
import 'widgets/milestone_card.dart';
import 'widgets/session_card.dart';

/// One post, on its own page: the card the feed would show, with its Like
/// and Comments where they always are — the cards carry both themselves,
/// so this page is the card, air, and the way back, which is where every
/// pushed page has it: the tab bar's centre slot.
///
/// Reached from a notice and from a profile's strips and grids. A post
/// nobody is allowed to see can never arrive here: the query that found
/// it already required the reader to be in its audience.
class SinglePostScreen extends StatelessWidget {
  const SinglePostScreen({super.key, required this.post});

  final Post post;

  @override
  Widget build(BuildContext context) {
    final scale = figmaScale(context);
    final now = DateTime.now();
    final Widget card = switch (post) {
      final MilestonePost p => MilestoneCard(post: p),
      final SessionPost p => SessionCard(post: p),
    };
    final line = switch (post) {
      final MilestonePost p => milestoneLine(p, now: now),
      // On its own, and as old as it likes: no day, the line it always had.
      final SessionPost p => dayLine(DayItem([p]), now: now),
    };
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: kSpacingSection * scale,
            vertical: kSpacingSection * scale,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Who posted it, above the card, as in the feed.
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: kPostCardInset),
                child: PostHeader(author: post.author, authorUid: post.authorUid, line: line),
              ),
              card,
            ],
          ),
        ),
      ),
      // Back where the tab bar's centre slot is, as every pushed page.
      bottomNavigationBar: ProfileActionBar(
        slots: [
          null,
          ProfileBarSlot(
            label: 'Back',
            onTap: () => Navigator.of(context).maybePop(),
          ),
          null,
        ],
      ),
    );
  }
}

/// Open [post] on its own page.
Future<void> showSinglePost(BuildContext context, Post post) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => SinglePostScreen(post: post)),
    );
