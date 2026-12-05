import 'package:cloud_firestore/cloud_firestore.dart' show Source;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/features/photos/collage_selection.dart';
import 'package:sondr/features/photos/collages_repository.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/photos/photo_refresh.dart';
import 'package:sondr/features/photos/photos_repository.dart';

/// The band providers the Milestones page read, kept now that "Your work"
/// has replaced the page: Profile's strip and the milestone Edit read them.
void main() {
  test('the band photos are kept once nobody is listening', () async {
    // The last listener goes away — as it does when the detail is popped —
    // and the provider is NOT disposed: the next read is the same answer,
    // with no second fetch. Without keepAlive it would be re-created, and
    // the first frame after re-opening would be empty again.
    final photos = _CountingPhotos();
    final container = ProviderContainer(
      overrides: [photosRepositoryProvider.overrideWithValue(photos)],
    );
    addTearDown(container.dispose);

    final sub = container.listen(bandPhotosProvider('t|20'), (_, _) {});
    expect((await container.read(bandPhotosProvider('t|20').future)).length, 1);
    expect(photos.forTaskCalls, 1);

    sub.close();
    await container.pump(); // let any disposal happen

    expect(container.read(bandPhotosProvider('t|20')).hasValue, isTrue);
    expect(photos.forTaskCalls, 1, reason: 'kept, so not fetched again');
  });

  testWidgets('invalidatePhotoViews re-reads the kept band photos', (tester) async {
    final photos = _CountingPhotos();
    late WidgetRef outerRef;
    await tester.pumpWidget(ProviderScope(
      overrides: [photosRepositoryProvider.overrideWithValue(photos)],
      child: MaterialApp(
        home: Consumer(builder: (context, ref, _) {
          outerRef = ref;
          final v = ref.watch(bandPhotosProvider('t|20'));
          return Text(v.hasValue ? 'loaded ${v.value!.length}' : 'loading');
        }),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('loaded 1'), findsOneWidget);
    expect(photos.forTaskCalls, 1);

    // A write tells every surface, and only then is it read again.
    invalidatePhotoViews(outerRef);
    await tester.pumpAndSettle();
    expect(photos.forTaskCalls, 2);
    expect(find.text('loaded 1'), findsOneWidget);
  });

}

/// A photo store that counts its reads. Everything the providers under test
/// do not touch falls through to noSuchMethod.
class _CountingPhotos implements PhotosRepository {
  /// Reads answered from the cache — the ones a cold open pays for. Local-first
  /// also asks the server once behind every cached answer; that is counted
  /// apart, so "fetched again" means a second cache read, not the follow-up.
  int forTaskCalls = 0;
  int serverCalls = 0;
  static const Photo _one = Photo(
    taskId: 't', taskName: 'T', dayKey: '2026-10-01', timestamp: 7,
    sessionSeconds: 60, photoUrl: '', storagePath: '', cumulativeSeconds: 100,
  );

  @override
  Future<List<Photo>> photosForTask(String taskId) async {
    forTaskCalls++;
    return [_one];
  }

  @override
  Future<List<Photo>> photosForTaskFrom(String taskId, {Source source = Source.serverAndCache}) async {
    if (source == Source.server) {
      serverCalls++;
      return [_one];
    }
    return photosForTask(taskId);
  }

  @override
  Future<List<Photo>> photosForBand(String taskId, int milestoneHours) async =>
      bandPhotos(await photosForTask(taskId), milestoneHours);

  @override
  Future<List<Photo>> photosForBandFrom(String taskId, int milestoneHours, {Source source = Source.serverAndCache}) async =>
      bandPhotos(await photosForTaskFrom(taskId, source: source), milestoneHours);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
