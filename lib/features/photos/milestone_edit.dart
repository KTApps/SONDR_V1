import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/greyscale_tokens.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/figma_scale.dart';
import '../../shared/back_chevron.dart';
import '../../shared/ring/ring_dial.dart';
import '../../shared/ring/ring_metrics.dart';
import '../../shared/sondr_action.dart';
import '../tasks/models/task.dart';
import 'collages_repository.dart';
import 'models/photo.dart';
import 'photo_refresh.dart';
import 'photo_viewer_sets.dart';
import 'photo_viewer.dart';
import 'widgets/collage_grid.dart';

/// A milestone's Edit, as it was on the Milestones page: its ring and its
/// task, its photos, and Edit — tap photos out of the collage, keep at
/// least one, Save. Opened from a milestone on "Your work". The post keeps
/// its own copy of what it was shared with.
class MilestoneEditScreen extends StatelessWidget {
  const MilestoneEditScreen({super.key, required this.task, required this.bandHours});

  final Task task;
  final int bandHours;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: sondrBackBar(context),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: BandEntry(task: task, bandHours: bandHours),
        ),
      ),
    );
  }
}

/// A completed milestone ring with its figure in the middle.
///
/// One shape for the whole feature: the task rows anchor on a large one, the
/// journey's band headers on a small one. Always a FULL ring at the bright
/// emphasis tone — these are stretches already finished, never progress
/// (that distinction is [ProgressRing]'s, and it is why this passes
/// highlightedSegment rather than letting the palette ramp).
class DoneRing extends StatelessWidget {
  const DoneRing({super.key, required this.size, required this.label});

  final double size;
  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);
    return RingDial(
      size: size * scale,
      // The app's one ring weight, the same the profile's rings and Home's
      // day dials take — so a ring is the same thickness wherever it stands,
      // at Ø56 in the journey header or Ø40 beside a band.
      outerStroke: ringStroke(scale),
      taskSegments: const [1.0],
      highlightedSegment: 0,
      habitProgress: 0,
      showInnerRing: false,
      center: Text(
        label,
        style: theme.textTheme.bodyMedium?.copyWith(
          fontSize: 12 * scale,
          fontWeight: FontWeight.w700,
          color: tokens.textPrimary,
        ),
      ),
    );
  }
}

/// One finished stretch: its ring, its label, its photos, and the curation
/// that was already here.
///
/// Photos come from the stored [Collage] when there is one — that is the
/// curated or auto-composed set, and editing it is what Edit saves. With no
/// collage doc yet the full band is shown instead, so a stretch is never
/// blank just because nothing has composed it.
class BandEntry extends ConsumerStatefulWidget {
  const BandEntry({
    super.key,
    required this.task,
    required this.bandHours,
    this.initial,
  });

  final Task task;
  final int bandHours;

  /// What to draw before the provider has answered — the strip hands the
  /// stretch it was already showing, so the detail is built on its first
  /// frame. Once the provider answers, the provider wins.
  final BandDetail? initial;

  @override
  ConsumerState<BandEntry> createState() => _BandEntryState();
}

class _BandEntryState extends ConsumerState<BandEntry> {
  bool _editing = false;
  bool _saving = false;
  final Set<String> _removed = {};

  void _toggle(Photo p) => setState(() {
        if (!_removed.remove(p.id)) _removed.add(p.id);
      });

  void _cancel() => setState(() {
        _removed.clear();
        _editing = false;
      });

  Future<void> _save(List<Photo> photos) async {
    final repo = ref.read(collagesRepositoryProvider);
    if (repo == null) return;
    final kept = [for (final p in photos) if (!_removed.contains(p.id)) p.id];
    if (kept.isEmpty) return; // guarded by min-1, belt-and-braces
    setState(() => _saving = true);
    try {
      await repo.saveEdited(widget.task.id, widget.bandHours, kept);
      invalidatePhotoViews(ref);
      if (mounted) {
        setState(() {
          _removed.clear();
          _editing = false;
          _saving = false;
        });
      }
    } catch (e) {
      debugPrint('SONDR collage edit save error: $e');
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);

    // One answer, from one provider: the collage, the band and the crossing
    // photo resolved together, so the grid is built once. Until it answers,
    // what the strip handed over (if anything) is drawn; nothing is said
    // about the stretch otherwise — "No photos from this stretch." is an
    // answer, and a frame that has not asked yet must not give it.
    final detail = ref
            .watch(bandDetailProvider('${widget.task.id}|${widget.bandHours}'))
            .value ??
        widget.initial;
    final loaded = detail != null;
    final photos = detail?.photos ?? const <Photo>[];

    final keptCount = photos.length - _removed.length;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        24 * scale,
        0,
        24 * scale,
        kSpacingSection * scale,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              DoneRing(size: 40, label: '${widget.bandHours}h'),
              SizedBox(width: kSpacingBase * scale),
              Expanded(
                child: Text(
                  // The ring beside this already reads "40h", so repeating
                  // the figure in words said nothing. The task's name does.
                  widget.task.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: 15 * scale,
                    fontWeight: FontWeight.w700,
                    color: tokens.textPrimary,
                  ),
                ),
              ),
              if (loaded && photos.isNotEmpty && !_editing)
                SondrAction(
                  label: 'Edit',
                  supporting: true,
                  fontSize: kRowActionSize,
                  onPressed: () => setState(() => _editing = true),
                ),
            ],
          ),
          SizedBox(height: kSpacingBase * scale),
          // A stretch with nothing in it says so in one quiet line. A grid of
          // nothing would read as a loading failure.
          if (!loaded)
            const SizedBox.shrink()
          else if (photos.isEmpty)
            Text(
              'No photos from this stretch.',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 13 * scale,
                color: tokens.textSecondary,
              ),
            )
          else
            CollageGrid(
              photos: photos,
              removedIds: _editing ? _removed : null,
              onToggleRemove: _editing ? _toggle : null,
              canMark: _editing ? (_) => keptCount > 1 : null,
              onOpen: (p) {
                final set = bandViewerSet(detail);
                showPhotoViewer(context, photos: set, index: viewerIndexOf(set, p));
              },
            ),
          if (_editing) ...[
            SizedBox(height: kSpacingBase * scale),
            Row(
              children: [
                Text(
                  '$keptCount kept',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: 13 * scale,
                    color: tokens.textSecondary,
                  ),
                ),
                const Spacer(),
                SondrAction(
                  label: _saving ? 'Saving…' : 'Save',
                  fontSize: kRowActionSize,
                  onPressed: _saving ? null : () => _save(photos),
                ),
                SizedBox(width: SondrActionPair.gap * scale),
                SondrAction(
                  label: 'Cancel',
                  supporting: true,
                  fontSize: kRowActionSize,
                  onPressed: _saving ? null : _cancel,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

