import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/features/feed/firebase_share_backend.dart';

/// The post, written alone. Up to 115 a milestone's notices went in the
/// same batch; the rules' 20 lookups a write capped that at 20 friends, and
/// a post to more was refused whole. The server writes them now.
void main() {
  test('a milestone post lands alone, with no notice beside it, whatever its audience', () async {
    final db = FakeFirebaseFirestore();
    final friends = [for (var i = 0; i < 200; i++) 'f$i'];
    await writePost(
      db: db,
      postId: 'p1',
      doc: {'authorUid': 'me', 'audience': ['me', ...friends], 'type': 'milestone'},
      landed: () async => false,
    );
    final post = await db.collection('posts').doc('p1').get();
    expect(post.exists, isTrue);
    expect(post.data()!['type'], 'milestone');
    expect((post.data()!['audience'] as List).length, 201);
    for (final u in ['f0', 'f199']) {
      final n = await db.collection('notifications').doc(u).collection('items').get();
      expect(n.docs, isEmpty, reason: u);
    }
  });
}
