import { strict as assert } from 'node:assert';
import { after, before, beforeEach, describe, it } from 'node:test';
import { readFileSync } from 'node:fs';
import {
  initializeTestEnvironment,
  assertFails,
  assertSucceeds,
} from '@firebase/rules-unit-testing';
import {
  FieldPath, Timestamp, arrayRemove, arrayUnion, collection, collectionGroup, deleteDoc, doc, documentId, getDoc, getDocs,
  deleteField, increment, limit, orderBy, query, runTransaction, serverTimestamp, setDoc, updateDoc, where,
  writeBatch,
} from 'firebase/firestore';

/**
 * The one thing the Dart suite cannot see.
 *
 * Rules are not filters. A query succeeds only if the rules can prove every
 * matching document is readable without evaluating them one at a time — so a
 * read rule that depends on per-document data the query does not constrain
 * makes the WHOLE query fail with permission-denied, rather than returning
 * the rows that are allowed. A reader who has been pruned out of one comment
 * must get a shorter thread, never an error.
 */

const A = 'uid_author';
const B = 'uid_blocked';
const C = 'uid_friend';
/// A fourth party, friends with nobody — the stranger's view of a profile.
const D = 'uid_stranger';
/// Somebody else, whose uid a forged notice claims.
const E_UID = 'uid_other';

/// The friendships document id for a pair. Byte-identical to
/// Friendship.pairId in lib/features/friends/models/friendship.dart AND to
/// pairId() in firestore.rules; the test below proves all three agree by
/// writing with one and reading under the other.
function pairId(a, b) { return [a, b].sort().join('__'); }

let env;

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-sondr',
    firestore: {
      rules: readFileSync(new URL('../../firestore.rules', import.meta.url), 'utf8'),
      host: '127.0.0.1',
      port: 8080,
    },
    storage: {
      rules: readFileSync(new URL('../../storage.rules', import.meta.url), 'utf8'),
      host: '127.0.0.1',
      port: 9199,
    },
  });
});

after(async () => { await env?.cleanup(); });

/** Seed as admin, bypassing rules. */
async function seed(fn) {
  await env.withSecurityRulesDisabled(async (ctx) => { await fn(ctx.firestore()); });
}

function as(uid) { return env.authenticatedContext(uid).firestore(); }

describe('posts', () => {
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/p1'), {
        authorUid: A, audience: [A, B, C], createdAt: 1, caption: 'x',
      });
      await setDoc(doc(db, 'posts/p2'), {
        authorUid: A, audience: [A, C], createdAt: 2, caption: 'y',
      });
    });
  });

  it('a post carrying the story fields is accepted — nothing validates keys', async () => {
    const db = as(A);
    await assertSucceeds(setDoc(doc(db, 'posts/story1'), {
      authorUid: A, audience: [A, B], type: 'milestone', createdAt: serverTimestamp(),
      taskName: 'Spanish', milestoneHours: 20, totalHours: 21,
      photos: [{ url: 'u', storagePath: 'p', sessionIndex: 0 }],
      sessions: [{ at: 1000, seconds: 3600, photo: true }],
      unit: 'session',
    }));
    // Leave the fixtures as the other tests expect them.
    await assertSucceeds(deleteDoc(doc(db, 'posts/story1')));
  });

  it('the feed query returns what the reader is in', async () => {
    const q = query(collection(as(C), 'posts'),
      where('audience', 'array-contains', C), orderBy('createdAt', 'desc'));
    const snap = await assertSucceeds(getDocs(q));
    assert.equal(snap.size, 2);
  });

  it('a pruned reader gets a SHORTER feed, not an error', async () => {
    const q = query(collection(as(B), 'posts'),
      where('audience', 'array-contains', B), orderBy('createdAt', 'desc'));
    const snap = await assertSucceeds(getDocs(q));
    assert.equal(snap.size, 1, 'B should see only the post they are still in');
  });

  it('an unfiltered feed query is denied outright', async () => {
    await assertFails(getDocs(collection(as(B), 'posts')));
  });

  it('a pending post from an old build reaches nobody but its author, who may only delete it', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/pending1'), {
        authorUid: A, audience: [A], pending: true, type: 'milestone', createdAt: 5,
        taskName: 'Spanish', milestoneHours: 20, totalHours: 20, photos: [{ url: 'file:///x.jpg', storagePath: '' }],
      });
    });
    await assertSucceeds(getDoc(doc(as(A), 'posts/pending1')));
    await assertFails(getDoc(doc(as(B), 'posts/pending1')));
    // The old finishing update touched `pending`, which no update may now.
    await assertFails(updateDoc(doc(as(A), 'posts/pending1'), {
      audience: [A], pending: false, photos: [{ url: 'https://x/0.jpg', storagePath: 'users/A/posts/pending1/0.jpg' }],
    }));
    // What the share job does with one: deletes it.
    await assertSucceeds(deleteDoc(doc(as(A), 'posts/pending1')));
  });

  it('the author may prune the audience', async () => {
    await assertSucceeds(
      updateDoc(doc(as(A), 'posts/p1'), { audience: [A, C] }));
  });

  it('a reader may not rewrite someone else\'s audience', async () => {
    await assertFails(
      updateDoc(doc(as(C), 'posts/p2'), { audience: [A, C, B] }));
  });
});

describe('posts: when, and what the author may change', () => {
  const now = () => Timestamp.now();
  const minutes = (m) => Timestamp.fromMillis(Date.now() + m * 60 * 1000);
  const base = {
    authorUid: A, audience: [A, C], type: 'session', caption: 'x',
    taskName: 'Golf', sessionSeconds: 600, likeCount: 0, commentCount: 0,
    photos: [{ url: 'u0', storagePath: 'p0' }],
  };

  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), { users: [A, C].sort(), status: 'accepted' });
      await setDoc(doc(db, 'friendships/' + pairId(A, B)), { users: [A, B].sort(), status: 'pending' });
      await setDoc(doc(db, 'posts/m1'), {
        ...base, type: 'milestone', milestoneHours: 20, totalHours: 20, createdAt: now(),
        audience: [A],
        photos: [{ url: 'u0', storagePath: 'p0', sessionIndex: 0 }, { url: 'u1', storagePath: 'p1', sessionIndex: 1 }],
      });
      await setDoc(doc(db, 'posts/s1'), { ...base, createdAt: now() });
      await setDoc(doc(db, 'posts/old'), { ...base, createdAt: Timestamp.fromMillis(Date.now() - 2 * 86400000) });
      await setDoc(doc(db, 'posts/m2'), {
        ...base, type: 'milestone', milestoneHours: 20, totalHours: 20,
        createdAt: Timestamp.fromMillis(Date.now() - 30 * 86400000),
      });
    });
  });

  it('a post written with the server\'s time is accepted', async () => {
    await assertSucceeds(setDoc(doc(as(A), 'posts/new1'), { ...base, createdAt: serverTimestamp() }));
  });

  it('within the grace for older builds, a phone\'s clock is accepted', async () => {
    await assertSucceeds(setDoc(doc(as(A), 'posts/new2'), { ...base, createdAt: minutes(-5) }));
  });

  it('a createdAt away from the server\'s time is refused', async () => {
    await assertFails(setDoc(doc(as(A), 'posts/bad1'), { ...base, createdAt: minutes(-60) }));
    await assertFails(setDoc(doc(as(A), 'posts/bad2'), { ...base, createdAt: minutes(30) }));
    await assertFails(setDoc(doc(as(A), 'posts/bad3'), { ...base, createdAt: 5 }));
    await assertFails(setDoc(doc(as(A), 'posts/bad4'), { ...base }));
  });

  it('the author may hide a photo page: page false on one photo', async () => {
    await assertSucceeds(updateDoc(doc(as(A), 'posts/m1'), {
      photos: [{ url: 'u0', storagePath: 'p0', sessionIndex: 0 }, { url: 'u1', storagePath: 'p1', sessionIndex: 1, page: false }],
    }));
  });

  it('nobody else may', async () => {
    await assertFails(updateDoc(doc(as(C), 'posts/s1'), { photos: [] }));
  });

  it('the author may let one accepted friend in, appended', async () => {
    await assertSucceeds(updateDoc(doc(as(A), 'posts/m1'), { audience: arrayUnion(C) }));
  });

  it('but never a stranger, a pending request, or two at once', async () => {
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { audience: arrayUnion(D) }));
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { audience: arrayUnion(B) }));
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { audience: [A] .concat([C, D]) }));
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { audience: [C, A, D] }));
  });

  it('the author may narrow the audience', async () => {
    await assertSucceeds(updateDoc(doc(as(A), 'posts/old'), { audience: arrayRemove(C) }));
  });

  it('the author may not change the type, the author, when, or what it logged', async () => {
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { type: 'milestone' }));
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { authorUid: D }));
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { createdAt: serverTimestamp() }));
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { sessionSeconds: 99999 }));
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { firstSession: true }));
  });

  it('the author may never raise their own counts in an edit', async () => {
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { likeCount: increment(2) }));
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { commentCount: increment(5) }));
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { caption: 'z', likeCount: increment(1) }));
    await assertFails(updateDoc(doc(as(A), 'posts/s1'), { photos: [], commentCount: increment(1) }));
  });

  it('an author\'s own like or comment still counts, one at a time, the reader\'s way', async () => {
    // The ±1 beside a like or a comment is the reader path, which the
    // author is on too as a member of the audience. Unchanged.
    await assertSucceeds(updateDoc(doc(as(A), 'posts/s1'), { likeCount: increment(1) }));
    await assertSucceeds(updateDoc(doc(as(A), 'posts/s1'), { likeCount: increment(-1) }));
    await assertSucceeds(updateDoc(doc(as(A), 'posts/s1'), { commentCount: increment(1) }));
    await assertSucceeds(updateDoc(doc(as(A), 'posts/s1'), { commentCount: increment(-1) }));
  });

  it('the author may still edit the caption and take counters down in bulk', async () => {
    await assertSucceeds(updateDoc(doc(as(A), 'posts/s1'), { caption: 'y' }));
    await assertSucceeds(updateDoc(doc(as(A), 'posts/s1'), { likeCount: increment(-3), commentCount: increment(-2) }));
  });

  it('a reader still nudges a counter by one, and only that', async () => {
    await assertSucceeds(updateDoc(doc(as(C), 'posts/s1'), { likeCount: increment(1) }));
    await assertFails(updateDoc(doc(as(C), 'posts/s1'), { likeCount: increment(2) }));
    await assertFails(updateDoc(doc(as(C), 'posts/s1'), { caption: 'mine' }));
  });

  it('the last day\'s posts: allowed for an audience member', async () => {
    const q = query(collection(as(C), 'posts'),
      where('audience', 'array-contains', C),
      where('createdAt', '>', Timestamp.fromMillis(Date.now() - 86400000)),
      orderBy('createdAt', 'desc'));
    const snap = await assertSucceeds(getDocs(q));
    assert.ok(snap.docs.every((d) => d.id !== 'old' && d.id !== 'm2'), 'nothing older than a day');
    assert.ok(snap.docs.some((d) => d.id === 's1'));
  });

  it('the milestones, paged: allowed for an audience member', async () => {
    const q = query(collection(as(C), 'posts'),
      where('type', '==', 'milestone'),
      where('audience', 'array-contains', C),
      orderBy('createdAt', 'desc'), limit(20));
    const snap = await assertSucceeds(getDocs(q));
    assert.ok(snap.docs.some((d) => d.id === 'm2'), 'a month-old milestone is still there');
    assert.ok(snap.docs.every((d) => d.data().type === 'milestone'));
  });

  it('both queries without the audience filter, or for someone else, are denied', async () => {
    await assertFails(getDocs(query(collection(as(D), 'posts'),
      where('createdAt', '>', Timestamp.fromMillis(Date.now() - 86400000)), orderBy('createdAt', 'desc'))));
    await assertFails(getDocs(query(collection(as(D), 'posts'),
      where('type', '==', 'milestone'), orderBy('createdAt', 'desc'), limit(20))));
    await assertFails(getDocs(query(collection(as(D), 'posts'),
      where('type', '==', 'milestone'), where('audience', 'array-contains', C),
      orderBy('createdAt', 'desc'), limit(20))));
  });
});

describe('comments', () => {
  beforeEachSeed();

  function beforeEachSeed() {
    before(async () => {
      await env.clearFirestore();
      await seed(async (db) => {
        await setDoc(doc(db, 'posts/p1'), {
          authorUid: C, audience: [A, B, C], createdAt: 1,
        });
        // A's comment, still visible to everyone in the post audience.
        await setDoc(doc(db, 'posts/p1/comments/c1'), {
          authorUid: A, audience: [A, B, C], text: 't', createdAt: 1,
        });
        // A's comment, pruned so B is no longer in it.
        await setDoc(doc(db, 'posts/p1/comments/c2'), {
          authorUid: A, audience: [A, C], text: 't', createdAt: 2,
        });
      });
    });
  }

  it('a reader in every audience sees the whole thread', async () => {
    const q = query(collection(as(C), 'posts/p1/comments'),
      where('audience', 'array-contains', C), orderBy('createdAt'));
    const snap = await assertSucceeds(getDocs(q));
    assert.equal(snap.size, 2);
  });

  it('a pruned reader gets a SHORTER thread, not an error', async () => {
    const q = query(collection(as(B), 'posts/p1/comments'),
      where('audience', 'array-contains', B), orderBy('createdAt'));
    const snap = await assertSucceeds(getDocs(q));
    assert.equal(snap.size, 1, 'B should see only the comment they are still in');
  });

  it('a thread query without the audience filter is denied outright', async () => {
    await assertFails(
      getDocs(query(collection(as(B), 'posts/p1/comments'), orderBy('createdAt'))));
  });

  it('someone outside the POST audience sees nothing, even if named in a comment',
    async () => {
      await seed(async (db) => {
        await setDoc(doc(db, 'posts/p1/comments/c3'), {
          authorUid: A, audience: [A, 'uid_outsider'], text: 't', createdAt: 3,
        });
      });
      const q = query(collection(as('uid_outsider'), 'posts/p1/comments'),
        where('audience', 'array-contains', 'uid_outsider'), orderBy('createdAt'));
      await assertFails(getDocs(q));
    });

  it('a comment must be created with the post\'s audience, exactly', async () => {
    await assertSucceeds(setDoc(doc(as(B), 'posts/p1/comments/ok'), {
      authorUid: B, audience: [A, B, C], text: 't', createdAt: 9,
    }));
  });

  it('a forged audience is denied — wider', async () => {
    await assertFails(setDoc(doc(as(B), 'posts/p1/comments/bad1'), {
      authorUid: B, audience: [A, B, C, 'uid_stranger'], text: 't', createdAt: 9,
    }));
  });

  it('a forged audience is denied — narrower', async () => {
    await assertFails(setDoc(doc(as(B), 'posts/p1/comments/bad2'), {
      authorUid: B, audience: [B], text: 't', createdAt: 9,
    }));
  });

  it('the author may narrow their own comment\'s audience', async () => {
    await assertSucceeds(
      updateDoc(doc(as(A), 'posts/p1/comments/c1'), { audience: [A, C] }));
  });

  it('widening an audience to an arbitrary list is denied', async () => {
    await assertFails(
      updateDoc(doc(as(A), 'posts/p1/comments/c2'), { audience: [A, B, C, D] }));
  });

  it('the author may widen their comment to exactly the post\'s audience', async () => {
    // c2 was pruned to [A, C]; the post reaches [A, B, C]. Following the
    // post is allowed — this is how a comment lets a new friend in.
    await assertSucceeds(
      updateDoc(doc(as(A), 'posts/p1/comments/c2'), { audience: [A, B, C] }));
  });

  it('a non-author may not widen it, even to the post\'s audience', async () => {
    await assertFails(
      updateDoc(doc(as(C), 'posts/p1/comments/c2'), { audience: [A, B, C] }));
  });

  it('changing the text alongside the audience is denied', async () => {
    await assertFails(updateDoc(doc(as(A), 'posts/p1/comments/c1'),
      { audience: [A], text: 'rewritten' }));
  });

  it('someone else may not prune your comment', async () => {
    await assertFails(
      updateDoc(doc(as(C), 'posts/p1/comments/c1'), { audience: [A] }));
  });
});

describe('who liked a post', () => {
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/p1'), {
        authorUid: A, audience: [A, B, C], createdAt: 1,
      });
    });
  });

  it('a liker can create and delete their own like', async () => {
    await assertSucceeds(setDoc(doc(as(C), 'posts/p1/likes/' + C), { at: 1 }));
    await assertSucceeds(deleteDoc(doc(as(C), 'posts/p1/likes/' + C)));
  });

  it('a liker cannot write a like in someone else\'s name', async () => {
    await assertFails(setDoc(doc(as(C), 'posts/p1/likes/' + B), { at: 1 }));
  });

  it('someone the post does not reach can neither like nor look', async () => {
    await assertFails(setDoc(doc(as(D), 'posts/p1/likes/' + D), { at: 1 }));
    await assertFails(getDocs(collection(as(D), 'posts/p1/likes')));
  });

  it('anyone the post reaches can list the likes — the author included', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/p1/likes/' + C), { at: 1 });
      await setDoc(doc(db, 'posts/p1/likes/' + B), { at: 2 });
    });
    const mine = await assertSucceeds(
      getDocs(query(collection(as(A), 'posts/p1/likes'), orderBy('at', 'desc'))));
    assert.deepEqual(mine.docs.map((d) => d.id), [B, C]);
    const theirs = await assertSucceeds(getDocs(collection(as(B), 'posts/p1/likes')));
    assert.equal(theirs.size, 2);
  });
});

describe('replies', () => {
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/p1'), { authorUid: C, audience: [A, B, C], createdAt: 1 });
      await setDoc(doc(db, 'posts/p1/comments/top'), {
        authorUid: A, audience: [A, B, C], text: 't', createdAt: 1,
      });
      await setDoc(doc(db, 'posts/p1/comments/reply1'), {
        authorUid: B, audience: [A, B, C], text: 'r', createdAt: 2, parentId: 'top',
      });
    });
  });

  it('a reply names an existing top-level comment on the same post', async () => {
    await assertSucceeds(setDoc(doc(as(C), 'posts/p1/comments/r2'), {
      authorUid: C, audience: [A, B, C], text: 'ok', createdAt: 3, parentId: 'top',
    }));
  });

  it('a reply to a missing parent is refused', async () => {
    await assertFails(setDoc(doc(as(C), 'posts/p1/comments/r3'), {
      authorUid: C, audience: [A, B, C], text: 'x', createdAt: 3, parentId: 'nope',
    }));
  });

  it('a reply to a reply is refused — one level, never deeper', async () => {
    await assertFails(setDoc(doc(as(C), 'posts/p1/comments/r4'), {
      authorUid: C, audience: [A, B, C], text: 'x', createdAt: 3, parentId: 'reply1',
    }));
  });

  it("the parent's author may delete a reply under their comment", async () => {
    await assertSucceeds(deleteDoc(doc(as(A), 'posts/p1/comments/reply1')));
  });

  it('nobody else may delete somebody\'s reply', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/p1/comments/reply5'), {
        authorUid: B, audience: [A, B, C], text: 'r', createdAt: 2, parentId: 'top',
      });
    });
    // D is a stranger to the post. C, who IS its author, may clear it —
    // see "what a deletion may reach": a post's author takes down what is
    // under their own post.
    await assertFails(deleteDoc(doc(as(D), 'posts/p1/comments/reply5')));
  });
});

describe('notifications', () => {
  const base = (type, extra = {}) => ({
    type, actorUid: A, actorHandle: 'tom', at: serverTimestamp(), ...extra,
  });
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      // A and C are friends; A and D are strangers; B invited A.
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), {
        users: [A, C].sort(), status: 'accepted', requestedBy: C,
      });
      await setDoc(doc(db, 'posts/p1'), { authorUid: C, audience: [A, C], createdAt: 1 });
      await setDoc(doc(db, 'usernames/bee'), { uid: B });
    });
  });

  // Each notice is written the way the app writes it: in one batch with
  // the thing it announces. On its own, afterwards, it is refused — see
  // "a notice lands only with its event".
  const likeWith = (id, notice) => {
    const db = as(A);
    const b = writeBatch(db);
    b.set(doc(db, 'users/' + A + '/likes/p1'), { createdAt: serverTimestamp() });
    b.set(doc(db, 'posts/p1/likes/' + A), { at: serverTimestamp() });
    b.set(doc(db, 'notifications/' + C + '/items/' + id), notice);
    return b.commit();
  };
  const commentWith = (commentId, items) => {
    const db = as(A);
    const b = writeBatch(db);
    b.set(doc(db, 'posts/p1/comments/' + commentId), {
      authorUid: A, text: 't', audience: [A, C], createdAt: serverTimestamp(),
    });
    for (const [id, notice] of items) b.set(doc(db, 'notifications/' + C + '/items/' + id), notice);
    return b.commit();
  };
  const milestoneWith = (postId, id, notice) => {
    const db = as(A);
    const b = writeBatch(db);
    b.set(doc(db, 'posts/' + postId), {
      authorUid: A, type: 'milestone', audience: [A, C], createdAt: serverTimestamp(),
    });
    b.set(doc(db, 'notifications/' + C + '/items/' + id), notice);
    return b.commit();
  };

  it('a like goes to a friend, with exact keys', async () => {
    await assertSucceeds(likeWith('n1', base('like', { postId: 'p1' })));
  });

  it('a like with a stray key is refused', async () => {
    // Refused for the key alone: the like it would go with is A's
    // first, so only the stray key can be what fails it.
    await seed(async (db) => { await deleteDoc(doc(db, 'posts/p1/likes/' + A)); await deleteDoc(doc(db, 'users/' + A + '/likes/p1')); });
    await assertFails(likeWith('n2', base('like', { postId: 'p1', extra: 1 })));
  });

  it('a like to a stranger is refused', async () => {
    await assertFails(setDoc(doc(as(A), 'notifications/' + D + '/items/n3'),
      base('like', { postId: 'p1' })));
  });

  it('nothing to yourself', async () => {
    await assertFails(setDoc(doc(as(A), 'notifications/' + A + '/items/n4'),
      base('like', { postId: 'p1' })));
  });

  it('the actor must be the signed-in user', async () => {
    await assertFails(setDoc(doc(as(C), 'notifications/' + A + '/items/n5'),
      base('like', { postId: 'p1' })));
  });

  it('the clock is the server\'s', async () => {
    await assertFails(setDoc(doc(as(A), 'notifications/' + C + '/items/n6'),
      { ...base('like', { postId: 'p1' }), at: 123 }));
  });

  it('a comment and a reply carry the comment id', async () => {
    await assertSucceeds(commentWith('c1', [
      ['n7', base('comment', { postId: 'p1', commentId: 'c1' })],
      ['n8', base('reply', { postId: 'p1', commentId: 'c1' })],
    ]));
    await assertFails(commentWith('c2', [['n9', base('comment', { postId: 'p1' })]]));
  });

  it('a milestone carries the task and the hours', async () => {
    await assertSucceeds(milestoneWith('m1', 'n10',
      base('milestone', { postId: 'm1', taskName: 'Spanish', hours: 20 })));
    await assertFails(milestoneWith('m2', 'n11',
      base('milestone', { postId: 'm2', taskName: 'Spanish' })));
  });

  it('a request notice lands with the request, in one batch — and not without it', async () => {
    const db = as(A);
    const b = writeBatch(db);
    b.set(doc(db, 'friendships/' + pairId(A, D)), {
      users: [A, D].sort(), status: 'pending', requestedBy: A,
      profiles: { [A]: { username: 'tom', displayName: 'Tom' } },
    });
    b.set(doc(db, 'notifications/' + D + '/items/req1'), base('request'));
    await assertSucceeds(b.commit());
    // A stranger with no request standing cannot say "wants to be friends".
    await assertFails(setDoc(doc(as(C), 'notifications/' + D + '/items/req2'),
      { type: 'request', actorUid: C, actorHandle: 'cass', at: serverTimestamp() }));
  });

  it('an acceptance lands with the accept', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'friendships/' + pairId(A, B)), {
        users: [A, B].sort(), status: 'pending', requestedBy: B,
        profiles: { [B]: { username: 'bee', displayName: 'Bee' } },
      });
    });
    const db = as(A);
    const b = writeBatch(db);
    b.update(doc(db, 'friendships/' + pairId(A, B)), {
      status: 'accepted', acceptedAt: serverTimestamp(),
      [`profiles.${A}`]: { username: 'tom', displayName: 'Tom' },
    });
    b.set(doc(db, 'publicProfiles/' + A + '/friends/' + B), { since: serverTimestamp() });
    b.set(doc(db, 'publicProfiles/' + B + '/friends/' + A), { since: serverTimestamp() });
    b.set(doc(db, 'notifications/' + B + '/items/acc1'), base('accepted'));
    await assertSucceeds(b.commit());
  });

  it('an invite notice lands with the invite record', async () => {
    const db = as(A);
    const b = writeBatch(db);
    b.set(doc(db, 'invites/' + A), { invitedBy: B, invitedByHandle: 'bee', at: serverTimestamp() });
    b.set(doc(db, 'notifications/' + B + '/items/inv1'), base('invite'));
    await assertSucceeds(b.commit());
    await assertFails(setDoc(doc(as(C), 'notifications/' + B + '/items/inv2'),
      { type: 'invite', actorUid: C, actorHandle: 'cass', at: serverTimestamp() }));
  });

  it('the recipient reads and deletes; an outsider does neither; nobody updates', async () => {
    const mine = await assertSucceeds(getDocs(query(
      collection(as(C), 'notifications/' + C + '/items'), orderBy('at', 'desc'), limit(100))));
    assert.ok(mine.size >= 1);
    // The inbox is never browsable by anyone but its owner, actor or not.
    await assertFails(getDocs(collection(as(A), 'notifications/' + C + '/items')));
    await assertFails(updateDoc(doc(as(C), 'notifications/' + C + '/items/n1'), { type: 'reply' }));
    await assertSucceeds(deleteDoc(doc(as(C), 'notifications/' + C + '/items/n1')));
    // B neither received n7 nor caused it (A did), so it is not theirs.
    await assertFails(deleteDoc(doc(as(B), 'notifications/' + C + '/items/n7')));
    // A, who caused it, may take it back — see "the notices an account
    // leaves in other people's inboxes".
    await assertSucceeds(deleteDoc(doc(as(A), 'notifications/' + C + '/items/n7')));
  });
});

describe('finding my own comments to prune', () => {
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/p1'), { authorUid: C, audience: [A, B, C], createdAt: 1 });
      await setDoc(doc(db, 'posts/p2'), { authorUid: B, audience: [A, B], createdAt: 2 });
      await setDoc(doc(db, 'posts/p1/comments/c1'), {
        authorUid: A, audience: [A, B, C], text: 't', createdAt: 1 });
      await setDoc(doc(db, 'posts/p2/comments/c2'), {
        authorUid: A, audience: [A, B], text: 't', createdAt: 2 });
      await setDoc(doc(db, 'posts/p1/comments/c3'), {
        authorUid: C, audience: [A, B, C], text: 't', createdAt: 3 });
    });
  });

  it('the collection-group query returns my comments across posts', async () => {
    const { collectionGroup } = await import('firebase/firestore');
    const q = query(collectionGroup(as(A), 'comments'), where('authorUid', '==', A));
    const snap = await assertSucceeds(getDocs(q));
    assert.equal(snap.size, 2);
  });

  it('it cannot be used to read anyone else\'s', async () => {
    const { collectionGroup } = await import('firebase/firestore');
    const q = query(collectionGroup(as(A), 'comments'), where('authorUid', '==', C));
    await assertFails(getDocs(q));
  });

  it('an unfiltered collection-group query is denied', async () => {
    const { collectionGroup } = await import('firebase/firestore');
    await assertFails(getDocs(collectionGroup(as(A), 'comments')));
  });
});

/**
 * A profile for OTHER people.
 *
 * Nothing under users/{uid} is readable cross-user, so the facts a profile
 * shows are published into publicProfiles/{uid} by their owner, and their
 * friend list is mirrored into a subcollection whose PATH names the owner —
 * which is the only shape a friends-only list query can prove.
 */
describe('publicProfiles', () => {
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'usernames/ada'), { uid: A });
      await setDoc(doc(db, 'usernames/cass'), { uid: C });
      await setDoc(doc(db, 'publicProfiles/' + A), {
        handle: 'ada', displayName: 'Ada', hours: 41, updatedAt: 1,
      });
    });
  });

  it('any signed-in user can read one', async () => {
    const snap = await assertSucceeds(getDoc(doc(as(D), 'publicProfiles/' + A)));
    assert.equal(snap.data().hours, 41);
  });

  it('a signed-out reader cannot', async () => {
    await assertFails(
      getDoc(doc(env.unauthenticatedContext().firestore(), 'publicProfiles/' + A)));
  });

  it('only the owner writes it', async () => {
    await assertSucceeds(setDoc(doc(as(A), 'publicProfiles/' + A), {
      handle: 'ada', displayName: 'Ada', hours: 42, updatedAt: 2,
    }));
    await assertFails(setDoc(doc(as(C), 'publicProfiles/' + A), {
      handle: 'ada', displayName: 'Not Ada', hours: 999, updatedAt: 3,
    }));
  });

  it('a handle the usernames index does not give them is refused', async () => {
    // Cass's own doc may not claim Ada's handle, and may not claim a handle
    // nobody has registered.
    await assertFails(setDoc(doc(as(C), 'publicProfiles/' + C), {
      handle: 'ada', displayName: 'Cass', hours: 1, updatedAt: 1,
    }));
    await assertFails(setDoc(doc(as(C), 'publicProfiles/' + C), {
      handle: 'nobody', displayName: 'Cass', hours: 1, updatedAt: 1,
    }));
    await assertSucceeds(setDoc(doc(as(C), 'publicProfiles/' + C), {
      handle: 'cass', displayName: 'Cass', hours: 1, updatedAt: 1,
    }));
  });

  describe('the photo', () => {
    const bucket = 'https://firebasestorage.googleapis.com/v0/b/sondr-cd439.firebasestorage.app/o/';
    const pathOf = (uid) => 'users/' + uid + '/profile/photo.jpg';
    const urlOf = (uid) =>
      bucket + 'users%2F' + uid + '%2Fprofile%2Fphoto.jpg?alt=media&token=abc-123';
    const ada = (photo) => setDoc(doc(as(A), 'publicProfiles/' + A), {
      handle: 'ada', displayName: 'Ada', hours: 42, updatedAt: 4, ...photo,
    }, { merge: true });

    it('its own profile copy is allowed', async () => {
      await assertSucceeds(ada({ photoUrl: urlOf(A), photoPath: pathOf(A) }));
    });

    it("another uid's copy is refused, by path or by address", async () => {
      await assertFails(ada({ photoUrl: urlOf(C), photoPath: pathOf(C) }));
      await assertFails(ada({ photoUrl: urlOf(A), photoPath: pathOf(C) }));
      await assertFails(ada({ photoUrl: urlOf(C), photoPath: pathOf(A) }));
    });

    it('any other address is refused', async () => {
      for (const url of [
        'https://example.com/ada.jpg',
        'https://example.com/' + urlOf(A),
        urlOf(A).replace('sondr-cd439', 'prodapp-b90ac'),
        bucket + 'users%2F' + A + '%2Fphotos%2Fp1.jpg?alt=media',
        bucket + 'users%2F' + A + '%2Fprofile%2Fphoto.jpg.evil',
      ]) {
        await assertFails(ada({ photoUrl: url, photoPath: pathOf(A) }));
      }
    });

    it('one without the other is refused', async () => {
      await assertFails(ada({ photoUrl: urlOf(A), photoPath: null }));
      await assertFails(ada({ photoUrl: null, photoPath: pathOf(A) }));
    });

    it('removing both is allowed, as null or as gone', async () => {
      await assertSucceeds(ada({ photoUrl: urlOf(A), photoPath: pathOf(A) }));
      await assertSucceeds(ada({ photoUrl: null, photoPath: null }));
      await assertSucceeds(ada({ photoUrl: urlOf(A), photoPath: pathOf(A) }));
      await assertSucceeds(setDoc(doc(as(A), 'publicProfiles/' + A), {
        handle: 'ada', displayName: 'Ada', hours: 42, updatedAt: 5,
      }));
    });
  });
});

describe('the friend mirror', () => {
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      // A and C are friends; A and D have a pending request; B is nobody's.
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), {
        users: [A, C].sort(), requestedBy: A, status: 'accepted',
      });
      // A asked D, so D is the one who can accept it.
      await setDoc(doc(db, 'friendships/' + pairId(A, D)), {
        users: [A, D].sort(), requestedBy: A, status: 'pending',
      });
      await setDoc(doc(db, 'publicProfiles/' + A + '/friends/' + C), { since: 1 });
    });
  });

  it('a friend can list it', async () => {
    const snap = await assertSucceeds(
      getDocs(collection(as(C), 'publicProfiles/' + A + '/friends')));
    assert.deepEqual(snap.docs.map((d) => d.id), [C]);
  });

  it('the owner can always list their own', async () => {
    await assertSucceeds(
      getDocs(collection(as(A), 'publicProfiles/' + A + '/friends')));
  });

  it('a stranger is denied, and so is a pending relationship', async () => {
    await assertFails(
      getDocs(collection(as(B), 'publicProfiles/' + A + '/friends')));
    await assertFails(
      getDocs(collection(as(D), 'publicProfiles/' + A + '/friends')));
  });

  it('the pair id the rules build is the one Dart writes', async () => {
    // The friendship was seeded under the SORTED id. The read above found it
    // from C's side; this finds it from A's, so neither order can be the
    // only one that works.
    await assertSucceeds(
      getDocs(collection(as(A), 'publicProfiles/' + C + '/friends')));
  });

  it('an entry without an accepted friendship behind it is refused', async () => {
    // A's request to D is still pending.
    await assertFails(
      setDoc(doc(as(D), 'publicProfiles/' + D + '/friends/' + A), { since: 1 }));
    await assertFails(
      setDoc(doc(as(D), 'publicProfiles/' + A + '/friends/' + D), { since: 1 }));
    // And nobody can invent a friendship that was never asked for.
    await assertFails(
      setDoc(doc(as(B), 'publicProfiles/' + B + '/friends/' + A), { since: 1 }));
  });

  it('an entry carrying more than `since` is refused', async () => {
    await assertFails(
      setDoc(doc(as(C), 'publicProfiles/' + C + '/friends/' + A),
        { since: 1, handle: 'ada' }));
  });

  it('the accepter writes both halves in the same batch as the accept', async () => {
    const pair = pairId(A, D);
    const db = as(D);
    const batch = writeBatch(db);
    batch.update(doc(db, 'friendships/' + pair), { status: 'accepted' });
    batch.set(doc(db, 'publicProfiles/' + D + '/friends/' + A), { since: 2 });
    batch.set(doc(db, 'publicProfiles/' + A + '/friends/' + D), { since: 2 });
    await assertSucceeds(batch.commit());
  });

  it('either party can delete either half', async () => {
    // C removes themselves from A's list, and A removes C's copy.
    await assertSucceeds(
      deleteDoc(doc(as(C), 'publicProfiles/' + A + '/friends/' + C)));
    await seed(async (db) => {
      await setDoc(doc(db, 'publicProfiles/' + C + '/friends/' + A), { since: 1 });
    });
    await assertSucceeds(
      deleteDoc(doc(as(A), 'publicProfiles/' + C + '/friends/' + A)));
    // Someone outside the pair cannot.
    await seed(async (db) => {
      await setDoc(doc(db, 'publicProfiles/' + A + '/friends/' + C), { since: 1 });
    });
    await assertFails(
      deleteDoc(doc(as(B), 'publicProfiles/' + A + '/friends/' + C)));
  });
});

describe('the posts on a profile', () => {
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      // Three of A's posts. C is in all three; B was pruned out of one;
      // D (a stranger) is in none.
      await setDoc(doc(db, 'posts/p1'), {
        authorUid: A, audience: [A, B, C], type: 'milestone', createdAt: 1 });
      await setDoc(doc(db, 'posts/p2'), {
        authorUid: A, audience: [A, C], type: 'session', createdAt: 2 });
      await setDoc(doc(db, 'posts/p3'), {
        authorUid: A, audience: [A, B, C], type: 'session', createdAt: 3 });
      // Someone else's post, to prove the author filter is doing something.
      await setDoc(doc(db, 'posts/p4'), {
        authorUid: C, audience: [A, B, C], type: 'session', createdAt: 4 });
    });
  });

  /** The query the profile screen runs. */
  function profilePosts(reader, author) {
    return query(
      collection(as(reader), 'posts'),
      where('authorUid', '==', author),
      where('audience', 'array-contains', reader),
      orderBy('createdAt', 'desc'),
      limit(100),
    );
  }

  it('returns the author\'s posts the reader is in', async () => {
    const snap = await assertSucceeds(getDocs(profilePosts(C, A)));
    assert.deepEqual(snap.docs.map((d) => d.id), ['p3', 'p2', 'p1']);
  });

  it('a pruned reader gets a SHORTER list, not an error', async () => {
    const snap = await assertSucceeds(getDocs(profilePosts(B, A)));
    assert.deepEqual(snap.docs.map((d) => d.id), ['p3', 'p1']);
  });

  it('a stranger gets an empty list, not an error', async () => {
    const snap = await assertSucceeds(getDocs(profilePosts(D, A)));
    assert.equal(snap.size, 0);
  });

  it('a non-author querying by authorUid alone is denied outright', async () => {
    // The audience clause has to be provable from the query. C is in every
    // one of these posts, and it still fails — the rule grants on audience
    // and the query does not constrain it, so the whole query goes rather
    // than the rows that are allowed.
    await assertFails(getDocs(query(
      collection(as(C), 'posts'),
      where('authorUid', '==', A),
      orderBy('createdAt', 'desc'),
    )));
  });
});

describe('a profile gives a block away nowhere', () => {
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      // A has blocked B: the friendship is gone and B is pruned out of the
      // audiences. B must not be able to tell any of that apart from "we
      // were never friends".
      await setDoc(doc(db, 'usernames/ada'), { uid: A });
      await setDoc(doc(db, 'publicProfiles/' + A), {
        handle: 'ada', displayName: 'Ada', hours: 41, updatedAt: 1 });
      await setDoc(doc(db, 'blocks/' + A + '__' + B), { blocker: A, blocked: B });
      await setDoc(doc(db, 'posts/p1'), {
        authorUid: A, audience: [A], type: 'milestone', createdAt: 1 });
    });
  });

  it('the blocked reader still reads the public profile normally', async () => {
    const snap = await assertSucceeds(getDoc(doc(as(B), 'publicProfiles/' + A)));
    assert.equal(snap.data().handle, 'ada');
    // Byte for byte what a stranger sees.
    const theirs = await assertSucceeds(getDoc(doc(as(D), 'publicProfiles/' + A)));
    assert.deepEqual(snap.data(), theirs.data());
  });

  it('their posts query is empty, exactly as a stranger\'s is', async () => {
    const mine = await assertSucceeds(getDocs(query(
      collection(as(B), 'posts'),
      where('authorUid', '==', A),
      where('audience', 'array-contains', B),
      orderBy('createdAt', 'desc'),
    )));
    assert.equal(mine.size, 0);
  });

  it('the friend list is denied the same way it is for a stranger', async () => {
    await assertFails(
      getDocs(collection(as(B), 'publicProfiles/' + A + '/friends')));
    await assertFails(
      getDocs(collection(as(D), 'publicProfiles/' + A + '/friends')));
  });

  it('the block document itself stays invisible to the person blocked', async () => {
    await assertFails(getDoc(doc(as(B), 'blocks/' + A + '__' + B)));
  });
});

/**
 * Reports.
 *
 * A report is a message to us: the client writes one and can never read,
 * change or withdraw it. The id is derived from the reporter and the
 * target, so telling us twice about the same thing is refused by the
 * rules rather than counted twice — which the app treats as success,
 * because the person has already told us.
 */
describe('reports', () => {
  const ok = {
    reporterUid: A,
    targetType: 'post',
    targetKey: 'p1',
    targetOwnerUid: C,
    reason: 'spam',
  };
  // A comment's key carries a slash; the id cannot, so it swaps it.
  const id = (uid, type, key) =>
    `${uid}__${type}__${key.split('/').join('_')}`;

  before(async () => {
    await env.clearFirestore();
  });

  it('a signed-in user can report a post, a comment and a person', async () => {
    const db = as(A);
    await assertSucceeds(
      setDoc(doc(db, 'reports/' + id(A, 'post', 'p1')), {
        ...ok,
        createdAt: serverTimestamp(),
      }),
    );
    await assertSucceeds(
      setDoc(doc(db, 'reports/' + id(A, 'comment', 'p1/c1')), {
        ...ok,
        targetType: 'comment',
        targetKey: 'p1/c1',
        reason: 'hate',
        createdAt: serverTimestamp(),
      }),
    );
    await assertSucceeds(
      setDoc(doc(db, 'reports/' + id(A, 'user', C)), {
        ...ok,
        targetType: 'user',
        targetKey: C,
        reason: 'other',
        createdAt: serverTimestamp(),
      }),
    );
  });

  it('telling us the same thing twice is refused', async () => {
    // The app reads this as "already reported" and says thank you anyway.
    await assertFails(
      setDoc(doc(as(A), 'reports/' + id(A, 'post', 'p1')), {
        ...ok,
        reason: 'violence',
        createdAt: serverTimestamp(),
      }),
    );
  });

  it('a report cannot be filed in someone else\'s name', async () => {
    await assertFails(
      setDoc(doc(as(B), 'reports/' + id(A, 'post', 'p9')), {
        ...ok,
        targetKey: 'p9',
        createdAt: serverTimestamp(),
      }),
    );
    // Nor under an id that does not match what it says.
    await assertFails(
      setDoc(doc(as(B), 'reports/' + id(B, 'post', 'p9')), {
        ...ok,
        reporterUid: B,
        targetKey: 'somethingelse',
        createdAt: serverTimestamp(),
      }),
    );
    // And not at their OWN id while naming somebody else as the reporter,
    // which is the way round the id alone does not catch.
    await assertFails(
      setDoc(doc(as(B), 'reports/' + id(B, 'post', 'p9')), {
        ...ok,
        reporterUid: A,
        targetKey: 'p9',
        createdAt: serverTimestamp(),
      }),
    );
  });

  it('the type and the reason have to be ones we know', async () => {
    await assertFails(
      setDoc(doc(as(B), 'reports/' + id(B, 'photo', 'p1')), {
        ...ok,
        reporterUid: B,
        targetType: 'photo',
        createdAt: serverTimestamp(),
      }),
    );
    await assertFails(
      setDoc(doc(as(B), 'reports/' + id(B, 'post', 'p1')), {
        ...ok,
        reporterUid: B,
        reason: 'boring',
        createdAt: serverTimestamp(),
      }),
    );
  });

  it('nothing may be smuggled in alongside, and nothing left out', async () => {
    await assertFails(
      setDoc(doc(as(B), 'reports/' + id(B, 'post', 'p2')), {
        ...ok,
        reporterUid: B,
        targetKey: 'p2',
        createdAt: serverTimestamp(),
        note: 'an extra field',
      }),
    );
    await assertFails(
      setDoc(doc(as(B), 'reports/' + id(B, 'post', 'p3')), {
        reporterUid: B,
        targetType: 'post',
        targetKey: 'p3',
        createdAt: serverTimestamp(),
      }),
    );
  });

  it('the time is the server\'s, not the phone\'s', async () => {
    await assertFails(
      setDoc(doc(as(B), 'reports/' + id(B, 'post', 'p4')), {
        ...ok,
        reporterUid: B,
        targetKey: 'p4',
        createdAt: new Date(2000, 0, 1),
      }),
    );
  });

  it('nobody reads a report back — not even the person who sent it', async () => {
    await assertFails(getDoc(doc(as(A), 'reports/' + id(A, 'post', 'p1'))));
    await assertFails(getDocs(collection(as(A), 'reports')));
    await assertFails(
      updateDoc(doc(as(A), 'reports/' + id(A, 'post', 'p1')), {
        reason: 'other',
      }),
    );
    await assertFails(deleteDoc(doc(as(A), 'reports/' + id(A, 'post', 'p1'))));
  });
});

/**
 * What the reporter stops seeing.
 *
 * Hiding is the reporter's own business and lives under their own
 * document, which the owner-only rule already covers — this pins that it
 * really is only theirs.
 */
describe('hidden things', () => {
  before(async () => {
    await env.clearFirestore();
  });

  it('a person hides something for themselves', async () => {
    await assertSucceeds(
      setDoc(doc(as(A), `users/${A}/hidden/post__p1`), {
        hiddenAt: serverTimestamp(),
      }),
    );
    await assertSucceeds(getDocs(collection(as(A), `users/${A}/hidden`)));
  });

  it('and nobody else can see or touch it', async () => {
    await assertFails(getDocs(collection(as(B), `users/${A}/hidden`)));
    await assertFails(
      setDoc(doc(as(B), `users/${A}/hidden/post__p2`), {
        hiddenAt: serverTimestamp(),
      }),
    );
  });
});

describe('giving up a handle', () => {
  /**
   * Deleting an account has to free its handle, and the client is the only
   * thing that can do it — there are no Cloud Functions here. So the
   * usernames index gained a delete rule, and this is the whole of what it
   * may allow: the owner, and nobody else.
   *
   * It stays immutable: an update would let a handle be pointed at another
   * uid in place, which is the theft the create rule exists to stop.
   */
  before(async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'usernames/ada'), { uid: A });
    });
  });

  it('the owner can give up their own handle', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'usernames/owned'), { uid: A });
    });
    await assertSucceeds(deleteDoc(doc(as(A), 'usernames/owned')));
  });

  it('nobody else can take it away from them', async () => {
    await assertFails(deleteDoc(doc(as(B), 'usernames/ada')));
    await assertFails(deleteDoc(doc(as(C), 'usernames/ada')));
  });

  it('a signed-out client cannot either', async () => {
    const anon = env.unauthenticatedContext().firestore();
    await assertFails(deleteDoc(doc(anon, 'usernames/ada')));
  });

  it('and it is still immutable — no update, by anyone', async () => {
    await assertFails(updateDoc(doc(as(A), 'usernames/ada'), { uid: B }));
    await assertFails(updateDoc(doc(as(B), 'usernames/ada'), { uid: B }));
  });

  it('once given up, somebody else can claim it', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'usernames/freed'), { uid: A });
    });
    // While A holds it, B cannot have it.
    await assertFails(setDoc(doc(as(B), 'usernames/freed'), { uid: B }));
    await assertSucceeds(deleteDoc(doc(as(A), 'usernames/freed')));
    await assertSucceeds(setDoc(doc(as(B), 'usernames/freed'), { uid: B }));
  });
});

describe('changing a handle, as ProfileRepository.claimHandle does it', () => {
  /**
   * The claim is one transaction: read the new handle, the profile and the
   * old handle; create the new entry, delete the old one if the index
   * still gives it to them, and name the new one in the profile. These run
   * that exact transaction, as the client, against the live rules — the
   * Dart suite's fake Firestore evaluates no rules at all.
   */
  class Taken extends Error {}

  async function claim(db, uid, handle) {
    const handleRef = doc(db, 'usernames/' + handle);
    const profileRef = doc(db, 'users/' + uid + '/meta/profile');
    await runTransaction(db, async (tx) => {
      const existing = await tx.get(handleRef);
      const profile = await tx.get(profileRef);
      const alreadyMine = existing.exists() && existing.get('uid') === uid;
      if (existing.exists() && !alreadyMine) throw new Taken();
      const old = (profile.exists() && profile.get('username')) || '';
      let release = null;
      if (old && old !== handle) {
        const oldRef = doc(db, 'usernames/' + old);
        const held = await tx.get(oldRef);
        if (held.exists() && held.get('uid') === uid) release = oldRef;
      }
      if (!alreadyMine) tx.set(handleRef, { uid });
      if (release) tx.delete(release);
      tx.set(profileRef, { username: handle, displayName: handle, createdAt: serverTimestamp() }, { merge: true });
    });
  }

  async function holder(handle) {
    let uid = null;
    await seed(async (db) => {
      const d = await getDoc(doc(db, 'usernames/' + handle));
      uid = d.exists() ? d.get('uid') : null;
    });
    return uid;
  }

  beforeEach(async () => {
    await env.clearFirestore();
  });

  it('a first claim passes the rules', async () => {
    await assertSucceeds(claim(as(A), A, 'ada'));
    assert.equal(await holder('ada'), A);
  });

  it('A then B: the move passes the rules, A is free and B is theirs', async () => {
    await assertSucceeds(claim(as(A), A, 'ada'));
    await assertSucceeds(claim(as(A), A, 'bea'));
    assert.equal(await holder('ada'), null, 'the old handle was given back');
    assert.equal(await holder('bea'), A);
  });

  it('and somebody else can then claim A', async () => {
    await assertSucceeds(claim(as(A), A, 'ada'));
    await assertSucceeds(claim(as(A), A, 'bea'));
    await assertSucceeds(claim(as(C), C, 'ada'));
    assert.equal(await holder('ada'), C);
  });

  it('a claim of a taken B fails and leaves A untouched', async () => {
    await assertSucceeds(claim(as(C), C, 'bea'));
    await assertSucceeds(claim(as(A), A, 'ada'));
    await assert.rejects(claim(as(A), A, 'bea'), Taken);
    assert.equal(await holder('ada'), A);
    assert.equal(await holder('bea'), C);
  });

  it('re-claiming the handle held writes only the profile, and passes', async () => {
    await assertSucceeds(claim(as(A), A, 'ada'));
    await assertSucceeds(claim(as(A), A, 'ada'));
    assert.equal(await holder('ada'), A);
  });

  it('the rules still refuse a transaction that would take somebody else\'s', async () => {
    await seed(async (db) => { await setDoc(doc(db, 'usernames/cass'), { uid: C }); });
    const db = as(A);
    await assertFails(runTransaction(db, async (tx) => {
      await tx.get(doc(db, 'usernames/cass'));
      tx.delete(doc(db, 'usernames/cass'));
    }));
    assert.equal(await holder('cass'), C);
  });
});

describe('blocking, from any profile — FriendsRepository.blockUser', () => {
  /**
   * The block batch used to delete the friendship unconditionally. Deleting
   * a friendship that does not exist is refused — the rule reads the
   * document's participants, and there is no document — so the block went
   * with it, and nobody but a friend could be blocked. The app now deletes
   * the friendship only when its own query finds one. These are its exact
   * batches.
   */
  function blockBatch(db, me, them, { withFriendship }) {
    const b = writeBatch(db);
    if (withFriendship) b.delete(doc(db, 'friendships/' + pairId(me, them)));
    b.delete(doc(db, 'publicProfiles/' + me + '/friends/' + them));
    b.delete(doc(db, 'publicProfiles/' + them + '/friends/' + me));
    b.set(doc(db, 'blocks/' + me + '__' + them), {
      blocker: me, blocked: them, username: 'x', displayName: 'X', createdAt: serverTimestamp(),
    });
    return b.commit();
  }

  async function hasFriendship(db, me, them) {
    const mine = await getDocs(query(collection(db, 'friendships'), where('users', 'array-contains', me)));
    return mine.docs.some((d) => d.id === pairId(me, them));
  }

  beforeEach(async () => {
    await env.clearFirestore();
  });

  it('the old batch — deleting a friendship that is not there — is refused', async () => {
    await assertFails(blockBatch(as(A), A, D, { withFriendship: true }));
  });

  it('a stranger can be blocked', async () => {
    const db = as(A);
    const exists = await assertSucceeds(hasFriendship(db, A, D));
    assert.equal(exists, false);
    await assertSucceeds(blockBatch(db, A, D, { withFriendship: exists }));
  });

  it('a friend can be blocked, and the friendship goes with it', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), { users: [A, C].sort(), requestedBy: A, status: 'accepted' });
      await setDoc(doc(db, 'publicProfiles/' + A + '/friends/' + C), { since: 1 });
      await setDoc(doc(db, 'publicProfiles/' + C + '/friends/' + A), { since: 1 });
    });
    const db = as(A);
    const exists = await hasFriendship(db, A, C);
    assert.equal(exists, true);
    await assertSucceeds(blockBatch(db, A, C, { withFriendship: exists }));
    await seed(async (admin) => {
      assert.equal((await getDoc(doc(admin, 'friendships/' + pairId(A, C)))).exists(), false);
      assert.equal((await getDoc(doc(admin, 'publicProfiles/' + C + '/friends/' + A))).exists(), false);
    });
  });

  it('somebody just unfriended can be blocked', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), { users: [A, C].sort(), requestedBy: A, status: 'accepted' });
    });
    const db = as(A);
    await assertSucceeds(deleteDoc(doc(db, 'friendships/' + pairId(A, C))));
    await assertSucceeds(blockBatch(db, A, C, { withFriendship: await hasFriendship(db, A, C) }));
  });

  it('somebody whose request is pending can be blocked', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), { users: [A, C].sort(), requestedBy: C, status: 'pending' });
    });
    const db = as(A);
    await assertSucceeds(blockBatch(db, A, C, { withFriendship: await hasFriendship(db, A, C) }));
  });
});

describe("a reply under somebody else's comment — PostsRepository.addComment", () => {
  /**
   * A post's audience is its AUTHOR's friends, so two commenters need not
   * be friends of each other. The reply's batch carried a notice to the
   * comment's author; a notice to a non-friend is refused, and the reply
   * was refused with it. The app now leaves that notice out.
   *
   * A posts. B and C are A's friends, not each other's. B comments; C
   * replies.
   */
  beforeEach(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      for (const f of [B, C]) {
        await setDoc(doc(db, 'friendships/' + pairId(A, f)), { users: [A, f].sort(), requestedBy: A, status: 'accepted' });
      }
      await setDoc(doc(db, 'posts/p1'), { authorUid: A, type: 'session', audience: [A, B, C], likeCount: 0, commentCount: 1 });
      await setDoc(doc(db, 'posts/p1/comments/c1'), { authorUid: B, text: 'hi', audience: [A, B, C] });
    });
  });

  function reply(db, { noticeToParent }) {
    const b = writeBatch(db);
    const ref = doc(collection(db, 'posts/p1/comments'));
    b.set(ref, { authorUid: C, author: {}, text: 'yo', audience: [A, B, C], createdAt: serverTimestamp(), parentId: 'c1' });
    b.update(doc(db, 'posts/p1'), { commentCount: increment(1) });
    if (noticeToParent) {
      b.set(doc(collection(db, 'notifications/' + B + '/items')), {
        type: 'reply', actorUid: C, actorHandle: 'c', at: serverTimestamp(), postId: 'p1', commentId: ref.id,
      });
    }
    b.set(doc(collection(db, 'notifications/' + A + '/items')), {
      type: 'comment', actorUid: C, actorHandle: 'c', at: serverTimestamp(), postId: 'p1', commentId: ref.id,
    });
    return b.commit();
  }

  it('the old batch — with a notice to the non-friend — is refused whole', async () => {
    await assertFails(reply(as(C), { noticeToParent: true }));
  });

  it('the reply posts once that notice is left out, and the post\'s author still hears', async () => {
    await assertSucceeds(reply(as(C), { noticeToParent: false }));
    await seed(async (db) => {
      assert.equal((await getDoc(doc(db, 'posts/p1'))).get('commentCount'), 2);
      assert.equal((await getDocs(collection(db, 'notifications/' + A + '/items'))).size, 1);
    });
  });

  it('between friends the reply notice still lands', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'friendships/' + pairId(B, C)), { users: [B, C].sort(), requestedBy: B, status: 'accepted' });
    });
    await assertSucceeds(reply(as(C), { noticeToParent: true }));
  });
});

describe('crediting a session — FirestoreTasksRepository.credit', () => {
  /**
   * A Stop adds to one day's figure on the server and records the session's
   * key, in one update; it never rewrites the task from the phone's copy,
   * which is how a second phone used to wipe the first one's day. These are
   * the app's exact writes on users/{uid}/tasks/{taskId}.
   */
  const TASK = 'users/' + A + '/tasks/t1';
  const DAY = '2026-12-12';

  beforeEach(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, TASK), {
        name: 'Golf', archived: false, createdAt: 1, secondsByDay: { [DAY]: 3600 }, creditedSessions: ['1'],
      });
    });
  });

  const credit = (db, path, seconds, key) => updateDoc(doc(db, path),
    new FieldPath('secondsByDay', DAY), increment(seconds), 'creditedSessions', arrayUnion(key));

  it('the owner adds to a day and records the session, in one update', async () => {
    await assertSucceeds(credit(as(A), TASK, 1800, '2'));
    await seed(async (db) => {
      const t = await getDoc(doc(db, TASK));
      assert.equal(t.get('secondsByDay')[DAY], 5400, 'added to, not replaced');
      assert.deepEqual(t.get('creditedSessions'), ['1', '2']);
      assert.equal(t.get('name'), 'Golf');
    });
  });

  it('two phones adding to the same day both count', async () => {
    await assertSucceeds(credit(as(A), TASK, 1800, '2'));
    await assertSucceeds(credit(as(A), TASK, 600, '3'));
    await seed(async (db) => {
      assert.equal((await getDoc(doc(db, TASK))).get('secondsByDay')[DAY], 6000);
    });
  });

  it('a first credit on a day with no figure yet', async () => {
    await assertSucceeds(updateDoc(doc(as(A), TASK),
      new FieldPath('secondsByDay', '2026-12-13'), increment(60), 'creditedSessions', arrayUnion('4')));
  });

  it('the retry of a credited session, the trim, and the archive flag', async () => {
    await assertSucceeds(updateDoc(doc(as(A), TASK), { creditedSessions: arrayUnion('1') }));
    await assertSucceeds(updateDoc(doc(as(A), TASK), { creditedSessions: arrayRemove('1') }));
    await assertSucceeds(updateDoc(doc(as(A), TASK), { archived: true }));
    await seed(async (db) => {
      assert.equal((await getDoc(doc(db, TASK))).get('secondsByDay')[DAY], 3600, 'the hours are untouched');
    });
  });

  it('a task deleted on another phone is not brought back', async () => {
    await assertSucceeds(deleteDoc(doc(as(A), TASK)));
    await assert.rejects(credit(as(A), TASK, 1800, '2'), (e) => e.code === 'not-found');
    await seed(async (db) => {
      assert.equal((await getDoc(doc(db, TASK))).exists(), false);
    });
  });

  it('nobody else can credit it', async () => {
    await assertFails(credit(as(B), TASK, 1800, '2'));
  });

  it('a guest credits their own task the same way', async () => {
    await seed(async (db) => { await setDoc(doc(db, 'users/' + D + '/tasks/t1'), { name: 'Run', secondsByDay: {} }); });
    const guest = env.authenticatedContext(D, { firebase: { sign_in_provider: 'anonymous' } }).firestore();
    await assertSucceeds(credit(guest, 'users/' + D + '/tasks/t1', 60, '9'));
  });
});

describe('what a leaving account may delete', () => {
  /**
   * The cascade runs on the client as the departing user, so every delete
   * it makes has to be one the rules already allow. These are those
   * deletes, each as the leaving user — and each as somebody else, because
   * a rule that lets anyone delete another person's post would be a far
   * worse bug than a handle left behind.
   *
   * A is leaving. C is their friend and stays.
   */
  before(async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'users/' + A + '/meta/profile'), { username: 'ada' });
      await setDoc(doc(db, 'users/' + A + '/tasks/t1'), { name: 'Golf' });
      await setDoc(doc(db, 'users/' + A + '/likes/p_c'), { at: 1 });
      await setDoc(doc(db, 'publicProfiles/' + A), {
        handle: 'ada', displayName: 'Ada', hours: 3,
        updatedAt: serverTimestamp(),
      });
      await setDoc(doc(db, 'publicProfiles/' + A + '/friends/' + C), { since: 1 });
      await setDoc(doc(db, 'publicProfiles/' + C + '/friends/' + A), { since: 1 });
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), {
        users: [A, C], requestedBy: A, status: 'accepted',
      });
      await setDoc(doc(db, 'blocks/' + A + '__' + B), { blocker: A, blocked: B });
      await setDoc(doc(db, 'blocks/' + B + '__' + A), { blocker: B, blocked: A });
      await setDoc(doc(db, 'posts/mine'), {
        authorUid: A, audience: [A, C], createdAt: serverTimestamp(),
        likeCount: 0, commentCount: 1,
      });
      await setDoc(doc(db, 'posts/theirs'), {
        authorUid: C, audience: [A, C], createdAt: serverTimestamp(),
        likeCount: 1, commentCount: 1,
      });
      await setDoc(doc(db, 'posts/theirs/comments/mine'), {
        authorUid: A, audience: [A, C], text: 'hi',
        createdAt: serverTimestamp(),
      });
    });
  });

  it('their own space, whatever is under it', async () => {
    const db = as(A);
    await assertSucceeds(deleteDoc(doc(db, 'users/' + A + '/meta/profile')));
    await assertSucceeds(deleteDoc(doc(db, 'users/' + A + '/tasks/t1')));
    await assertSucceeds(deleteDoc(doc(db, 'users/' + A + '/likes/p_c')));
  });

  it('their public profile and both halves of the friend mirror', async () => {
    const db = as(A);
    await assertSucceeds(
      deleteDoc(doc(db, 'publicProfiles/' + A + '/friends/' + C)),
    );
    // The half in the FRIEND's document — the one a stranger could never
    // touch — because unfriending has always cleared both.
    await assertSucceeds(
      deleteDoc(doc(db, 'publicProfiles/' + C + '/friends/' + A)),
    );
    await assertSucceeds(deleteDoc(doc(db, 'publicProfiles/' + A)));
  });

  it('the friendship, from either side', async () => {
    await assertSucceeds(
      deleteDoc(doc(as(A), 'friendships/' + pairId(A, C))),
    );
  });

  it('the blocks they placed, and NOT the ones placed on them', async () => {
    const db = as(A);
    await assertSucceeds(deleteDoc(doc(db, 'blocks/' + A + '__' + B)));
    // Left behind by decision: B's block on A is B's, and deleting it would
    // let a departing account clear itself off somebody else's list.
    await assertFails(deleteDoc(doc(db, 'blocks/' + B + '__' + A)));
  });

  it('their own posts and their own comments, never anyone else\'s', async () => {
    const db = as(A);
    await assertSucceeds(deleteDoc(doc(db, 'posts/theirs/comments/mine')));
    await assertSucceeds(deleteDoc(doc(db, 'posts/mine')));
    await assertFails(deleteDoc(doc(db, 'posts/theirs')));
  });

  it('a stranger may delete none of it', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'publicProfiles/' + A), { handle: 'ada', hours: 1 });
      await setDoc(doc(db, 'posts/again'), {
        authorUid: A, audience: [A, C], createdAt: serverTimestamp(),
        likeCount: 0, commentCount: 0,
      });
    });
    const db = as(D);
    await assertFails(deleteDoc(doc(db, 'publicProfiles/' + A)));
    await assertFails(deleteDoc(doc(db, 'posts/again')));
    await assertFails(deleteDoc(doc(db, 'users/' + A + '/meta/profile')));
  });
});

describe('the queries a leaving account runs', () => {
  /**
   * The deletes were tested and the QUERIES that find them were not, so a
   * query the rules refuse outright went to a device: every deletion failed
   * at the first statement, on a full account and an empty one alike.
   *
   * These are the cascade's own reads, run as the account that is leaving,
   * against the real rules. The Dart suite drives a fake Firestore, which
   * evaluates no rules at all, so this is the only place they can be
   * checked.
   *
   * A is leaving. C is their friend.
   */
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'users/' + A + '/likes/theirs'), { at: 1 });
      await setDoc(doc(db, 'users/' + A + '/photos/ph1'), {
        storagePath: 'users/' + A + '/photos/ph1.jpg',
      });
      await setDoc(doc(db, 'users/' + A + '/meta/profile'), { username: 'ada' });
      await setDoc(doc(db, 'publicProfiles/' + A), { handle: 'ada', hours: 1 });
      await setDoc(doc(db, 'publicProfiles/' + A + '/friends/' + C), { since: 1 });
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), {
        users: [A, C], requestedBy: A, status: 'accepted',
      });
      await setDoc(doc(db, 'blocks/' + A + '__' + B), { blocker: A, blocked: B });
      await setDoc(doc(db, 'posts/mine'), {
        authorUid: A, audience: [A, C], createdAt: 1,
        likeCount: 0, commentCount: 1,
      });
      await setDoc(doc(db, 'posts/theirs'), {
        authorUid: C, audience: [A, C], createdAt: 2,
        likeCount: 1, commentCount: 1,
      });
      await setDoc(doc(db, 'posts/theirs/comments/mine'), {
        authorUid: A, audience: [A, C], text: 'hi', createdAt: 3,
      });
    });
  });

  /** AccountCascade.run's first statement, and FirestoreAudiences.mine's. */
  function authoredPosts(uid) {
    return query(
      collection(as(uid), 'posts'),
      where('authorUid', '==', uid),
      where('audience', 'array-contains', uid),
      orderBy('createdAt', 'desc'),
    );
  }

  it('their own posts — authorUid AND audience', async () => {
    const snap = await assertSucceeds(getDocs(authoredPosts(A)));
    assert.deepEqual(snap.docs.map((d) => d.id), ['mine']);
  });

  it('the same query on an account with no posts at all', async () => {
    // The shape is what the rules judge, not the result: a query they
    // refuse fails just as hard when it would have returned nothing, which
    // is why an empty brand-new account failed exactly like a full one.
    const snap = await assertSucceeds(getDocs(authoredPosts(D)));
    assert.equal(snap.size, 0);
  });

  it('their comments, wherever they are', async () => {
    const snap = await assertSucceeds(getDocs(query(
      collectionGroup(as(A), 'comments'),
      where('authorUid', '==', A),
    )));
    assert.deepEqual(snap.docs.map((d) => d.ref.path),
      ['posts/theirs/comments/mine']);
  });

  it('their likes', async () => {
    const snap = await assertSucceeds(
      getDocs(collection(as(A), 'users/' + A + '/likes')),
    );
    assert.deepEqual(snap.docs.map((d) => d.id), ['theirs']);
  });

  it('their photos, for the Storage paths', async () => {
    const snap = await assertSucceeds(
      getDocs(collection(as(A), 'users/' + A + '/photos')),
    );
    assert.equal(snap.size, 1);
  });

  it('the handles to give back — every one the index holds under their uid', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'usernames/ada'), { uid: A });
      await setDoc(doc(db, 'usernames/ada_was'), { uid: A });
      await setDoc(doc(db, 'usernames/cass'), { uid: C });
    });
    const snap = await assertSucceeds(
      getDocs(query(collection(as(A), 'usernames'), where('uid', '==', A))),
    );
    assert.deepEqual(snap.docs.map((d) => d.id).sort(), ['ada', 'ada_was']);
  });

  it('their own friend mirror', async () => {
    const snap = await assertSucceeds(
      getDocs(collection(as(A), 'publicProfiles/' + A + '/friends')),
    );
    assert.deepEqual(snap.docs.map((d) => d.id), [C]);
  });

  it('their friendships', async () => {
    const snap = await assertSucceeds(getDocs(query(
      collection(as(A), 'friendships'),
      where('users', 'array-contains', A),
    )));
    assert.equal(snap.size, 1);
  });

  it('the blocks they placed', async () => {
    const snap = await assertSucceeds(getDocs(query(
      collection(as(A), 'blocks'),
      where('blocker', '==', A),
    )));
    assert.deepEqual(snap.docs.map((d) => d.id), [A + '__' + B]);
  });

  it('every one of those on an account that has nothing', async () => {
    // A brand-new account: the same reads, all of them empty, none of them
    // refused. This is the case the device failed on.
    await assertSucceeds(getDocs(authoredPosts(D)));
    await assertSucceeds(getDocs(query(
      collectionGroup(as(D), 'comments'),
      where('authorUid', '==', D),
    )));
    await assertSucceeds(getDocs(collection(as(D), 'users/' + D + '/likes')));
    await assertSucceeds(getDocs(collection(as(D), 'users/' + D + '/photos')));
    await assertSucceeds(getDoc(doc(as(D), 'users/' + D + '/meta/profile')));
    await assertSucceeds(
      getDocs(collection(as(D), 'publicProfiles/' + D + '/friends')),
    );
    await assertSucceeds(getDocs(query(
      collection(as(D), 'friendships'),
      where('users', 'array-contains', D),
    )));
    await assertSucceeds(getDocs(query(
      collection(as(D), 'blocks'),
      where('blocker', '==', D),
    )));
  });

  it('and the shape that was shipped is refused, for the author too', async () => {
    // The bug, pinned: authorUid alone, asked by the author themself.
    await assertFails(getDocs(query(
      collection(as(A), 'posts'),
      where('authorUid', '==', A),
      orderBy('createdAt', 'desc'),
    )));
    await assertFails(getDocs(query(
      collection(as(A), 'posts'),
      where('authorUid', '==', A),
    )));
  });
});

describe('the prune, end to end', () => {
  /**
   * The prune's own query was refused by the rules, its failures are
   * swallowed by design, and nothing noticed: a blocked person was never
   * taken out of the audience of posts that already existed, so they kept
   * seeing them. This is the whole flow against the real rules — the query
   * that finds A's posts, the arrayRemove that prunes B out of them, and
   * the proof that B can no longer read what they used to.
   */
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/old1'), {
        authorUid: A, audience: [A, B, C], createdAt: 1,
      });
      await setDoc(doc(db, 'posts/old2'), {
        authorUid: A, audience: [A, B, C], createdAt: 2,
      });
      // Somebody else's post B is in, which A must not touch.
      await setDoc(doc(db, 'posts/theirs'), {
        authorUid: C, audience: [A, B, C], createdAt: 3,
      });
      // A's comment under C's post, which carries its own audience.
      await setDoc(doc(db, 'posts/theirs/comments/mine'), {
        authorUid: A, audience: [A, B, C], text: 'hi', createdAt: 4,
      });
    });
  });

  /** What B can see of A's posts, which is B's feed, filtered. */
  async function feedOf(uid) {
    const snap = await getDocs(query(
      collection(as(uid), 'posts'),
      where('audience', 'array-contains', uid),
      orderBy('createdAt', 'desc'),
    ));
    return snap.docs.map((d) => d.id);
  }

  it('before: B sees both of A\'s posts', async () => {
    assert.deepEqual(await feedOf(B), ['theirs', 'old2', 'old1']);
  });

  it('the prune finds A\'s posts and A\'s comments, and prunes B out', async () => {
    // ONE instance: a batch and the references in it have to come from the
    // same Firestore, which `as()` mints fresh on every call.
    const db = as(A);
    // Exactly what FirestoreAudiences.mine() runs.
    const posts = await assertSucceeds(getDocs(query(
      collection(db, 'posts'),
      where('authorUid', '==', A),
      where('audience', 'array-contains', A),
      orderBy('createdAt', 'desc'),
    )));
    const comments = await assertSucceeds(getDocs(query(
      collectionGroup(db, 'comments'),
      where('authorUid', '==', A),
    )));
    const paths = [
      ...posts.docs.map((d) => d.ref.path),
      ...comments.docs.map((d) => d.ref.path),
    ];
    assert.deepEqual(paths.sort(),
      ['posts/old1', 'posts/old2', 'posts/theirs/comments/mine']);

    // And the write the pruner makes: one batch of arrayRemove.
    const batch = writeBatch(db);
    for (const path of paths) {
      batch.update(doc(db, path), { audience: arrayRemove(B) });
    }
    await assertSucceeds(batch.commit());
  });

  it('after: B cannot read A\'s posts, and C still can', async () => {
    assert.deepEqual(await feedOf(B), ['theirs']);
    assert.deepEqual(await feedOf(C), ['theirs', 'old2', 'old1']);
    // Not even one by one, which is the thing a feed query cannot prove.
    await assertFails(getDoc(doc(as(B), 'posts/old1')));
    await assertSucceeds(getDoc(doc(as(C), 'posts/old1')));
  });

  it('and B is out of A\'s comment under somebody else\'s post', async () => {
    const snap = await getDoc(doc(as(A), 'posts/theirs/comments/mine'));
    assert.equal(snap.data().audience.includes(B), false);
    assert.equal(snap.data().audience.includes(C), true);
  });

  it('C\'s own post was left alone', async () => {
    const snap = await getDoc(doc(as(C), 'posts/theirs'));
    assert.deepEqual(snap.data().audience, [A, B, C]);
  });

  it('a prune run twice removes nothing more', async () => {
    const db = as(A);
    const batch = writeBatch(db);
    batch.update(doc(db, 'posts/old1'), { audience: arrayRemove(B) });
    await assertSucceeds(batch.commit());
    const snap = await getDoc(doc(db, 'posts/old1'));
    assert.deepEqual(snap.data().audience, [A, C]);
  });
});

describe('who invited whom', () => {
  /**
   * One document per invited account, written once by that account.
   *
   * The handle travels with the uid so the pair can be read back without a
   * second lookup, and the rule checks the two against the usernames index
   * — an invite cannot credit somebody who does not hold that handle.
   */
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'usernames/ada'), { uid: A });
      await setDoc(doc(db, 'usernames/cass'), { uid: C });
    });
  });

  /** What the app writes when B says A invited them. */
  function invite(fields = {}) {
    return {
      invitedBy: A,
      invitedByHandle: 'ada',
      at: serverTimestamp(),
      ...fields,
    };
  }

  it('the invited account writes its own, once', async () => {
    await assertSucceeds(setDoc(doc(as(B), 'invites/' + B), invite()));
    // And only the once: it is a fact about how they arrived, not a
    // setting. A second create is an update of an existing document.
    await assertFails(setDoc(doc(as(B), 'invites/' + B), invite({
      invitedBy: C, invitedByHandle: 'cass',
    })));
    await assertFails(
      updateDoc(doc(as(B), 'invites/' + B), { invitedBy: C }),
    );
  });

  it('and reads it back; nobody else can', async () => {
    await assertSucceeds(getDoc(doc(as(B), 'invites/' + B)));
    await assertFails(getDoc(doc(as(A), 'invites/' + B)));
    await assertFails(getDoc(doc(as(D), 'invites/' + B)));
  });

  it('nobody can write an invite for somebody else', async () => {
    await assertFails(setDoc(doc(as(A), 'invites/' + D), invite()));
  });

  it('a guest cannot: there is no account for it to belong to', async () => {
    const guest = env
      .authenticatedContext(D, { firebase: { sign_in_provider: 'anonymous' } })
      .firestore();
    await assertFails(setDoc(doc(guest, 'invites/' + D), invite()));
  });

  it('the handle and the uid have to be the same person', async () => {
    // cass's handle, ada's uid.
    await assertFails(setDoc(doc(as(D), 'invites/' + D), invite({
      invitedByHandle: 'cass',
    })));
    // A handle nobody holds.
    await assertFails(setDoc(doc(as(D), 'invites/' + D), invite({
      invitedByHandle: 'nobody',
    })));
  });

  it('you cannot have invited yourself', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'usernames/dee'), { uid: D });
    });
    await assertFails(setDoc(doc(as(D), 'invites/' + D), invite({
      invitedBy: D, invitedByHandle: 'dee',
    })));
  });

  it('exactly those three fields, and the server\'s own clock', async () => {
    await assertFails(setDoc(doc(as(D), 'invites/' + D), invite({
      extra: 'no',
    })));
    await assertFails(setDoc(doc(as(D), 'invites/' + D), {
      invitedBy: A,
      at: serverTimestamp(),
    }));
    await assertFails(setDoc(doc(as(D), 'invites/' + D), invite({
      at: new Date(2000, 1, 1),
    })));
  });

  it('and deleting it is theirs alone — which is what leaving does', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'invites/' + C), {
        invitedBy: A, invitedByHandle: 'ada', at: new Date(),
      });
    });
    await assertFails(deleteDoc(doc(as(A), 'invites/' + C)));
    await assertSucceeds(deleteDoc(doc(as(C), 'invites/' + C)));
  });
});

describe('what a deletion may reach', () => {
  // A: the post's author. B and C: two people the post reaches.
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/p1'), { authorUid: A, audience: [A, B, C], createdAt: 1, likeCount: 2 });
      await setDoc(doc(db, 'posts/p1/likes/' + B), { at: 1 });
      await setDoc(doc(db, 'posts/p1/likes/' + C), { at: 2 });
      await setDoc(doc(db, 'users/' + B + '/likes/p1'), { createdAt: 1 });
      await setDoc(doc(db, 'users/' + C + '/likes/p1'), { createdAt: 2 });
      await setDoc(doc(db, 'posts/p1/comments/c1'), { authorUid: B, audience: [A, B, C], text: 't', createdAt: 1 });
      await setDoc(doc(db, 'posts/p1/comments/c2'), { authorUid: C, audience: [A, B, C], text: 'r', createdAt: 2, parentId: 'c1' });
      // Somebody else's post, with a like of B's on it.
      await setDoc(doc(db, 'posts/p2'), { authorUid: C, audience: [A, B, C], createdAt: 2, likeCount: 1 });
      await setDoc(doc(db, 'posts/p2/likes/' + B), { at: 1 });
      await setDoc(doc(db, 'users/' + B + '/likes/p2'), { createdAt: 1 });
    });
  });

  it('a liker takes their own like, its copy under the post and the count, in one batch', async () => {
    const db = as(B);
    const batch = writeBatch(db);
    batch.delete(doc(db, 'users/' + B + '/likes/p2'));
    batch.delete(doc(db, 'posts/p2/likes/' + B));
    batch.update(doc(db, 'posts/p2'), { likeCount: 0 });
    await assertSucceeds(batch.commit());
  });

  it("the post's author may clear a like, a comment and a reply under their own post", async () => {
    const db = as(A);
    await assertSucceeds(deleteDoc(doc(db, 'posts/p1/likes/' + B)));
    await assertSucceeds(deleteDoc(doc(db, 'posts/p1/comments/c2')));
    await assertSucceeds(deleteDoc(doc(db, 'posts/p1/comments/c1')));
  });

  it("the post's author may not take the mirror on its own, while the like it mirrors is still there", async () => {
    await assertFails(deleteDoc(doc(as(A), 'users/' + C + '/likes/p1')));
    // Still there, and still C's.
    await assertSucceeds(getDoc(doc(as(C), 'users/' + C + '/likes/p1')));
  });

  it('the mirror goes in the same batch as the like it mirrors', async () => {
    const db = as(A);
    const batch = writeBatch(db);
    batch.delete(doc(db, 'posts/p1/likes/' + C));
    batch.delete(doc(db, 'users/' + C + '/likes/p1'));
    await assertSucceeds(batch.commit());
  });

  it("the post's author may remove the liker's own mirror once the like is gone — that document and no other", async () => {
    const db = as(A);
    // B's like under the post was cleared by the test above, so the
    // mirror is now the author's to take.
    await assertSucceeds(deleteDoc(doc(db, 'users/' + B + '/likes/p1')));
    // Only that one document: nothing else of B's is reachable.
    await assertFails(getDoc(doc(db, 'users/' + B + '/likes/p1')));
    await assertFails(setDoc(doc(db, 'users/' + B + '/likes/p1'), { createdAt: 9 }));
    await assertFails(deleteDoc(doc(db, 'users/' + B + '/meta/profile')));
    await assertFails(deleteDoc(doc(db, 'users/' + B + '/tasks/t1')));
    await assertFails(getDoc(doc(db, 'users/' + B + '/likes/p2')));
  });

  it('a mirror for somebody ELSE\'s post is not the author\'s to touch', async () => {
    // p2 is C's post, so A may not reach B's mirror of it.
    await assertFails(deleteDoc(doc(as(A), 'users/' + B + '/likes/p2')));
  });

  it('a stranger may clear nothing of it', async () => {
    await assertFails(deleteDoc(doc(as(D), 'posts/p1/likes/' + C)));
    await assertFails(deleteDoc(doc(as(D), 'users/' + C + '/likes/p1')));
    await assertFails(deleteDoc(doc(as(B), 'users/' + C + '/likes/p1')));
  });

  it('a reader of the post may not clear somebody else\'s like or comment on it', async () => {
    // B is in the audience but is not the author.
    await assertFails(deleteDoc(doc(as(B), 'posts/p1/likes/' + C)));
    await assertFails(deleteDoc(doc(as(B), 'users/' + C + '/likes/p1')));
  });
});

describe("a post's author reading the comments under it", () => {
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/p1'), { authorUid: A, audience: [A, B, C], createdAt: 1, likeCount: 0, commentCount: 2 });
      await setDoc(doc(db, 'posts/p1/comments/c1'), { authorUid: B, audience: [A, B, C], text: 'seen', createdAt: 1 });
      // B narrowed this one away from the author. The per-document rule
      // hides it from A; the author's own rule does not.
      await setDoc(doc(db, 'posts/p1/comments/c2'), { authorUid: B, audience: [B, C], text: 'hidden', createdAt: 2 });
      await setDoc(doc(db, 'posts/p2'), { authorUid: C, audience: [A, C], createdAt: 2, likeCount: 0, commentCount: 0 });
    });
  });

  it('lists every comment under it, unfiltered, including one narrowed away from them', async () => {
    const snap = await assertSucceeds(getDocs(collection(as(A), 'posts/p1/comments')));
    assert.equal(snap.size, 2);
    assert.deepEqual(snap.docs.map((d) => d.id).sort(), ['c1', 'c2']);
  });

  it('and reads one of them on its own', async () => {
    await assertSucceeds(getDoc(doc(as(A), 'posts/p1/comments/c2')));
  });

  it('somebody who is neither the author nor in the comment may not list them', async () => {
    // D is a stranger to the post entirely.
    await assertFails(getDocs(collection(as(D), 'posts/p1/comments')));
    await assertFails(getDoc(doc(as(D), 'posts/p1/comments/c1')));
    // C is in the post's audience but is not its author, so the per-document
    // rule is all they have: a plain list is still refused.
    await assertFails(getDocs(collection(as(C), 'posts/p1/comments')));
    // With the filter the app's own reader carries, it works for them.
    await assertSucceeds(getDocs(query(
      collection(as(C), 'posts/p1/comments'), where('audience', 'array-contains', C), orderBy('createdAt'))));
  });

  it("and not over somebody else's post", async () => {
    await assertFails(getDocs(collection(as(A), 'posts/p2/comments')));
  });
});

describe('the notices an account leaves in other people\'s inboxes', () => {
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'notifications/' + A + '/items/n1'), { type: 'like', actorUid: B, actorHandle: 'b', postId: 'p1', at: 1 });
      await setDoc(doc(db, 'notifications/' + C + '/items/n2'), { type: 'like', actorUid: B, actorHandle: 'b', postId: 'p1', at: 2 });
      await setDoc(doc(db, 'notifications/' + A + '/items/n3'), { type: 'like', actorUid: C, actorHandle: 'c', postId: 'p1', at: 3 });
    });
  });

  it('the actor can find every notice they caused, wherever it landed', async () => {
    const q = query(collectionGroup(as(B), 'items'), where('actorUid', '==', B));
    const snap = await assertSucceeds(getDocs(q));
    assert.equal(snap.size, 2);
  });

  it('and take them back', async () => {
    await assertSucceeds(deleteDoc(doc(as(B), 'notifications/' + A + '/items/n1')));
    await assertSucceeds(deleteDoc(doc(as(B), 'notifications/' + C + '/items/n2')));
  });

  it('the recipient still has theirs, and can still clear it', async () => {
    await assertSucceeds(getDoc(doc(as(A), 'notifications/' + A + '/items/n3')));
    await assertSucceeds(deleteDoc(doc(as(A), 'notifications/' + A + '/items/n3')));
  });

  it('nobody else reaches a notice they neither received nor caused', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'notifications/' + A + '/items/n4'), { type: 'like', actorUid: C, actorHandle: 'c', postId: 'p1', at: 4 });
    });
    await assertFails(getDoc(doc(as(B), 'notifications/' + A + '/items/n4')));
    await assertFails(deleteDoc(doc(as(B), 'notifications/' + A + '/items/n4')));
    await assertFails(getDocs(query(collectionGroup(as(B), 'items'), where('actorUid', '==', C))));
    // And the whole inbox is still not browsable by an outsider.
    await assertFails(getDocs(collection(as(B), 'notifications/' + A + '/items')));
  });

  it('a notice is still never updated, by anyone', async () => {
    await assertFails(updateDoc(doc(as(B), 'notifications/' + A + '/items/n4'), { actorHandle: 'x' }));
    await assertFails(updateDoc(doc(as(A), 'notifications/' + A + '/items/n4'), { actorHandle: 'x' }));
  });
});

/**
 * End to end, against the real rules: the two deletions the app runs, in
 * the order and the batch shapes the Dart runs them in. Not a rule
 * checked in isolation — the whole sequence, as a client with no special
 * powers, asserting that what should go has gone and what should stay
 * has stayed.
 */
const BATCH = 450;

/// deletePostContents, as lib/features/feed/posts_repository.dart has it:
/// every read first, then batches that carry their own counter.
async function deletePostContents(db, postId) {
  const postRef = doc(db, 'posts/' + postId);
  const post = await getDoc(postRef);
  if (!post.exists()) return;
  const countsLikes = post.get('likeCount') !== undefined;
  const countsComments = post.get('commentCount') !== undefined;
  const likes = (await getDocs(collection(db, 'posts/' + postId + '/likes'))).docs;
  const comments = (await getDocs(collection(db, 'posts/' + postId + '/comments'))).docs;

  const likesPerBatch = Math.floor((BATCH - 1) / 2);
  for (let i = 0; i < likes.length; i += likesPerBatch) {
    const page = likes.slice(i, i + likesPerBatch);
    const batch = writeBatch(db);
    for (const like of page) {
      batch.delete(like.ref);
      batch.delete(doc(db, 'users/' + like.id + '/likes/' + postId));
    }
    if (countsLikes) batch.update(postRef, { likeCount: increment(-page.length) });
    await batch.commit();
  }
  const commentsPerBatch = BATCH - 1;
  for (let i = 0; i < comments.length; i += commentsPerBatch) {
    const page = comments.slice(i, i + commentsPerBatch);
    const batch = writeBatch(db);
    for (const c of page) batch.delete(c.ref);
    if (countsComments) batch.update(postRef, { commentCount: increment(-page.length) });
    await batch.commit();
  }
}

async function deletePost(db, postId) {
  await deletePostContents(db, postId);
  await deleteDoc(doc(db, 'posts/' + postId));
}

describe('deleting a post, end to end against the rules', () => {
  /// [like] a friend's like, [perPost] its copy under the post (an old
  /// like has none), [comment] a friend's comment, [reply] a friend's
  /// reply to it, [counters] whether the post carries them at all.
  async function makePost(id, { like = true, perPost = true, comment = true, reply = false, counters = true } = {}) {
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/' + id), {
        authorUid: A, audience: [A, B], createdAt: 1,
        ...(counters ? { likeCount: like ? 1 : 0, commentCount: (comment ? 1 : 0) + (reply ? 1 : 0) } : {}),
      });
      if (like) {
        await setDoc(doc(db, 'users/' + B + '/likes/' + id), { createdAt: 1 });
        if (perPost) await setDoc(doc(db, 'posts/' + id + '/likes/' + B), { at: 1 });
      }
      if (comment) {
        await setDoc(doc(db, 'posts/' + id + '/comments/c1'), { authorUid: B, audience: [A, B], text: 'nice', createdAt: 1 });
      }
      if (reply) {
        await setDoc(doc(db, 'posts/' + id + '/comments/r1'), { authorUid: B, audience: [A, B], text: 'more', createdAt: 2, parentId: 'c1' });
      }
    });
  }

  /// Nothing of the post left anywhere, checked with the rules off.
  async function assertGone(id) {
    await seed(async (db) => {
      assert.equal((await getDoc(doc(db, 'posts/' + id))).exists(), false, 'the post');
      assert.equal((await getDocs(collection(db, 'posts/' + id + '/likes'))).size, 0, 'its likes');
      assert.equal((await getDocs(collection(db, 'posts/' + id + '/comments'))).size, 0, 'its comments');
      assert.equal((await getDoc(doc(db, 'users/' + B + '/likes/' + id))).exists(), false, "the liker's mirror");
    });
  }

  beforeEach(async () => { await env.clearFirestore(); });

  it('a like and a comment from a friend — the shape that failed on the device', async () => {
    await makePost('p1');
    await assertSucceeds(deletePost(as(A), 'p1'));
    await assertGone('p1');
  });

  it('with a reply as well', async () => {
    await makePost('p2', { reply: true });
    await assertSucceeds(deletePost(as(A), 'p2'));
    await assertGone('p2');
  });

  it('a like and no comments', async () => {
    await makePost('p3', { comment: false });
    await assertSucceeds(deletePost(as(A), 'p3'));
    await assertGone('p3');
  });

  it('an older like: a mirror with no copy under the post', async () => {
    await makePost('p4', { perPost: false });
    await assertSucceeds(deletePost(as(A), 'p4'));
    // The mirror of a like the post never kept a copy of cannot be found
    // by the author, so it stays — naming a post that no longer exists.
    await seed(async (db) => {
      assert.equal((await getDoc(doc(db, 'posts/p4'))).exists(), false);
      assert.equal((await getDoc(doc(db, 'users/' + B + '/likes/p4'))).exists(), true);
    });
  });

  it('nothing under it at all', async () => {
    await makePost('p5', { like: false, comment: false });
    await assertSucceeds(deletePost(as(A), 'p5'));
    await assertGone('p5');
  });

  it('a post from before counters existed', async () => {
    await makePost('p6', { counters: false });
    await assertSucceeds(deletePost(as(A), 'p6'));
    await assertGone('p6');
  });

  it('a comment the writer narrowed away from the author still goes', async () => {
    await makePost('p7', { comment: false });
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/p7/comments/hidden'), { authorUid: B, audience: [B], text: 'x', createdAt: 1 });
    });
    await assertSucceeds(deletePost(as(A), 'p7'));
    await assertGone('p7');
  });

  it('halfway through, the counts still match what is under the post', async () => {
    await makePost('p8');
    const db = as(A);
    // The likes batch only: what an interruption before the comments
    // leaves behind.
    const postRef = doc(db, 'posts/p8');
    const batch = writeBatch(db);
    batch.delete(doc(db, 'posts/p8/likes/' + B));
    batch.delete(doc(db, 'users/' + B + '/likes/p8'));
    batch.update(postRef, { likeCount: increment(-1) });
    await assertSucceeds(batch.commit());
    await seed(async (raw) => {
      const p = await getDoc(doc(raw, 'posts/p8'));
      assert.equal(p.get('likeCount'), 0);
      assert.equal((await getDocs(collection(raw, 'posts/p8/likes'))).size, 0);
      assert.equal(p.get('commentCount'), 1);
      assert.equal((await getDocs(collection(raw, 'posts/p8/comments'))).size, 1);
    });
    // And running the whole thing again finishes it.
    await assertSucceeds(deletePost(as(A), 'p8'));
    await assertGone('p8');
  });

  it('nobody else can run it', async () => {
    await makePost('p9');
    await assertFails(deletePost(as(B), 'p9'));
    await assertFails(deletePost(as(D), 'p9'));
    await seed(async (db) => {
      assert.equal((await getDoc(doc(db, 'posts/p9'))).exists(), true);
    });
  });
});

describe('presence: who is in a session', () => {
  /**
   * presence/{uid} exists while its owner is in a session, and says nothing
   * else. Friends read it one person at a time; nobody lists it.
   */
  const HOUR = 3600 * 1000;
  const guest = () => env
    .authenticatedContext(D, { firebase: { sign_in_provider: 'anonymous' } })
    .firestore();

  /** What the app writes: the server's clock, and about a day to live. */
  function record(fields = {}) {
    return {
      updatedAt: serverTimestamp(),
      expiresAt: Timestamp.fromMillis(Date.now() + 24 * HOUR),
      ...fields,
    };
  }

  beforeEach(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      // A and C are friends; B has asked A, D has been asked by C.
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), {
        users: [A, C].sort(), requestedBy: A, status: 'accepted',
      });
      await setDoc(doc(db, 'friendships/' + pairId(A, B)), {
        users: [A, B].sort(), requestedBy: B, status: 'pending',
      });
      await setDoc(doc(db, 'presence/' + A), {
        updatedAt: Timestamp.now(), expiresAt: Timestamp.fromMillis(Date.now() + 24 * HOUR),
      });
    });
  });

  it('an upgraded guest is a guest to the rules until its token is refreshed', async () => {
    // Linking keeps the uid, and the rules read the TOKEN: the token minted
    // for the guest still says "anonymous" until a new one is fetched, so
    // the app refreshes it the moment the upgrade lands. Same uid, both.
    const stale = env
      .authenticatedContext(D, { firebase: { sign_in_provider: 'anonymous' } })
      .firestore();
    const fresh = env
      .authenticatedContext(D, { firebase: { sign_in_provider: 'password' } })
      .firestore();
    await assertFails(setDoc(doc(stale, 'presence/' + D), record()));
    await assertSucceeds(setDoc(doc(fresh, 'presence/' + D), record()));
  });

  it('the owner creates, refreshes and deletes their own', async () => {
    await assertSucceeds(setDoc(doc(as(C), 'presence/' + C), record()));
    await assertSucceeds(getDoc(doc(as(C), 'presence/' + C)));
    // A refresh is the same write again.
    await assertSucceeds(setDoc(doc(as(C), 'presence/' + C), record()));
    await assertSucceeds(updateDoc(doc(as(C), 'presence/' + C), record()));
    await assertSucceeds(deleteDoc(doc(as(C), 'presence/' + C)));
  });

  it('a guest cannot write one, but can delete one', async () => {
    await assertFails(setDoc(doc(guest(), 'presence/' + D), record()));
    await seed(async (db) => {
      await setDoc(doc(db, 'presence/' + D), {
        updatedAt: Timestamp.now(), expiresAt: Timestamp.fromMillis(Date.now() + HOUR),
      });
    });
    await assertSucceeds(deleteDoc(doc(guest(), 'presence/' + D)));
  });

  it('nobody writes or deletes somebody else\'s', async () => {
    await assertFails(setDoc(doc(as(C), 'presence/' + A), record()));
    await assertFails(updateDoc(doc(as(C), 'presence/' + A), record()));
    await assertFails(deleteDoc(doc(as(C), 'presence/' + A)));
    await assertFails(setDoc(doc(as(D), 'presence/' + C), record()));
  });

  it('an accepted friend can read it; a missing one is simply not there', async () => {
    const snap = await assertSucceeds(getDoc(doc(as(C), 'presence/' + A)));
    assert.equal(snap.exists(), true);
    const none = await assertSucceeds(getDoc(doc(as(A), 'presence/' + C)));
    assert.equal(none.exists(), false, 'not in a session, not an error');
  });

  it('a stranger, a pending request either way, and a guest are refused', async () => {
    await assertFails(getDoc(doc(as(D), 'presence/' + A)));
    await assertFails(getDoc(doc(as(B), 'presence/' + A)), 'the asker');
    await seed(async (db) => {
      await setDoc(doc(db, 'presence/' + B), {
        updatedAt: Timestamp.now(), expiresAt: Timestamp.fromMillis(Date.now() + HOUR),
      });
    });
    await assertFails(getDoc(doc(as(A), 'presence/' + B)), 'the asked');
    await assertFails(getDoc(doc(guest(), 'presence/' + A)));
  });

  it('after an unfriend the next read is refused, with nothing cleaned up', async () => {
    await assertSucceeds(getDoc(doc(as(C), 'presence/' + A)));
    await assertSucceeds(deleteDoc(doc(as(A), 'friendships/' + pairId(A, C))));
    await assertFails(getDoc(doc(as(C), 'presence/' + A)));
  });

  it('after a block the next read is refused', async () => {
    await assertSucceeds(getDoc(doc(as(C), 'presence/' + A)));
    const a = as(A);
    const batch = writeBatch(a);
    batch.delete(doc(a, 'friendships/' + pairId(A, C)));
    batch.set(doc(a, 'blocks/' + A + '__' + C), { blocker: A, blocked: C });
    await assertSucceeds(batch.commit());
    await assertFails(getDoc(doc(as(C), 'presence/' + A)));
  });

  it('nobody can list it, not even a friend or the owner', async () => {
    await assertFails(getDocs(collection(as(C), 'presence')));
    await assertFails(getDocs(collection(as(A), 'presence')));
    await assertFails(getDocs(query(collection(as(C), 'presence'), limit(1))));
  });

  it('only the two fields, the server\'s clock, and at most two days to live', async () => {
    const mine = () => doc(as(C), 'presence/' + C);
    await assertFails(setDoc(mine(), record({ taskName: 'Golf' })), 'an extra field');
    await assertFails(setDoc(mine(), { expiresAt: Timestamp.fromMillis(Date.now() + HOUR) }), 'no updatedAt');
    await assertFails(setDoc(mine(), { updatedAt: serverTimestamp() }), 'no expiresAt');
    await assertFails(setDoc(mine(), record({ updatedAt: Timestamp.now() })), 'a client clock');
    await assertFails(setDoc(mine(), record({ expiresAt: Timestamp.fromMillis(Date.now() + 72 * HOUR) })), '3 days out');
    await assertFails(setDoc(mine(), record({ expiresAt: Timestamp.fromMillis(Date.now() - HOUR) })), 'already expired');
    await assertFails(setDoc(mine(), record({ expiresAt: 'tomorrow' })), 'not a timestamp');
    await assertSucceeds(setDoc(mine(), record()));
  });
});

describe('deleting an account, end to end against the rules', () => {
  // ME is leaving. They liked and commented on a friend's post, were
  // liked and commented on in return, and left notices in two inboxes.
  const ME = A;
  const FRIEND = B;
  const OTHER = C;

  beforeEach(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      // Their own space.
      await setDoc(doc(db, 'users/' + ME + '/meta/profile'), { username: 'ada' });
      await setDoc(doc(db, 'users/' + ME + '/tasks/t1'), { name: 'Golf' });
      // This phone's push token.
      await setDoc(doc(db, 'users/' + ME + '/devices/tok-me'), { platform: 'ios', createdAt: 1, updatedAt: 1 });
      await setDoc(doc(db, 'usernames/ada'), { uid: ME });
      // A handle an older build never gave back when they changed it.
      await setDoc(doc(db, 'usernames/ada_was'), { uid: ME });
      // Somebody else's, which must stay.
      await setDoc(doc(db, 'usernames/cass'), { uid: FRIEND });
      await setDoc(doc(db, 'publicProfiles/' + ME), { handle: 'ada', hours: 3 });
      await setDoc(doc(db, 'publicProfiles/' + ME + '/friends/' + FRIEND), { since: 1 });
      await setDoc(doc(db, 'publicProfiles/' + FRIEND + '/friends/' + ME), { since: 1 });
      await setDoc(doc(db, 'friendships/' + pairId(ME, FRIEND)), {
        users: [ME, FRIEND].sort(), requestedBy: ME, status: 'accepted',
      });
      await setDoc(doc(db, 'invites/' + ME), { invitedBy: FRIEND, invitedByHandle: 'cass', at: 1 });
      // In a session when they left, and so was the friend.
      await setDoc(doc(db, 'presence/' + ME), { updatedAt: 1, expiresAt: 2 });
      await setDoc(doc(db, 'presence/' + FRIEND), { updatedAt: 1, expiresAt: 2 });

      // A post of theirs, liked and commented on by the friend.
      await setDoc(doc(db, 'posts/mine'), {
        authorUid: ME, audience: [ME, FRIEND], createdAt: 2, likeCount: 1, commentCount: 1,
      });
      await setDoc(doc(db, 'posts/mine/likes/' + FRIEND), { at: 1 });
      await setDoc(doc(db, 'users/' + FRIEND + '/likes/mine'), { createdAt: 1 });
      await setDoc(doc(db, 'posts/mine/comments/theirs'), {
        authorUid: FRIEND, audience: [ME, FRIEND], text: 'nice', createdAt: 1,
      });

      // The friend's post, which they liked and commented on.
      await setDoc(doc(db, 'posts/theirs'), {
        authorUid: FRIEND, audience: [ME, FRIEND], createdAt: 1, likeCount: 1, commentCount: 1,
      });
      await setDoc(doc(db, 'posts/theirs/likes/' + ME), { at: 1 });
      await setDoc(doc(db, 'users/' + ME + '/likes/theirs'), { createdAt: 1 });
      await setDoc(doc(db, 'posts/theirs/comments/by-me'), {
        authorUid: ME, audience: [ME, FRIEND], text: 'ta', createdAt: 1,
      });

      // Notices: two they caused, one they received, one of neither.
      await setDoc(doc(db, 'notifications/' + FRIEND + '/items/n1'), { type: 'like', actorUid: ME, actorHandle: 'ada', postId: 'theirs', at: 1 });
      await setDoc(doc(db, 'notifications/' + OTHER + '/items/n2'), { type: 'like', actorUid: ME, actorHandle: 'ada', postId: 'x', at: 2 });
      await setDoc(doc(db, 'notifications/' + ME + '/items/n3'), { type: 'like', actorUid: FRIEND, actorHandle: 'cass', postId: 'mine', at: 3 });
      await setDoc(doc(db, 'notifications/' + OTHER + '/items/n4'), { type: 'like', actorUid: FRIEND, actorHandle: 'cass', postId: 'y', at: 4 });
    });
  });

  /// AccountCascade.run, in its order, as a client.
  async function runCascade(db, uid) {
    const myPosts = await getDocs(query(collection(db, 'posts'),
      where('authorUid', '==', uid), where('audience', 'array-contains', uid), orderBy('createdAt', 'desc')));
    const myPostIds = new Set(myPosts.docs.map((d) => d.id));
    const myComments = (await getDocs(query(collectionGroup(db, 'comments'), where('authorUid', '==', uid)))).docs;
    // Every handle the index holds under this uid, not only the profile's.
    const handles = (await getDocs(query(collection(db, 'usernames'), where('uid', '==', uid)))).docs.map((d) => d.id);

    // Their inbox, then the notices they left elsewhere.
    for (const d of (await getDocs(collection(db, 'notifications/' + uid + '/items'))).docs) {
      await deleteDoc(d.ref);
    }
    for (const d of (await getDocs(query(collectionGroup(db, 'items'), where('actorUid', '==', uid)))).docs) {
      if (d.ref.parent.parent.id !== uid) await deleteDoc(d.ref);
    }

    // Their likes: mirror, copy under the post, and the count, together.
    for (const like of (await getDocs(collection(db, 'users/' + uid + '/likes'))).docs) {
      const postId = like.id;
      if (myPostIds.has(postId)) { await deleteDoc(like.ref); continue; }
      const batch = writeBatch(db);
      batch.delete(like.ref);
      batch.delete(doc(db, 'posts/' + postId + '/likes/' + uid));
      batch.update(doc(db, 'posts/' + postId), { likeCount: increment(-1) });
      await batch.commit();
    }

    // Their comments, wherever they are, with the counts they hold up.
    for (const c of myComments) {
      const postId = c.ref.path.split('/')[1];
      const batch = writeBatch(db);
      batch.delete(c.ref);
      if (!myPostIds.has(postId)) {
        batch.update(doc(db, 'posts/' + postId), { commentCount: increment(-1) });
      }
      await batch.commit();
    }

    // Their posts, contents first.
    for (const id of myPostIds) await deletePost(db, id);

    // The mirror both ways, the friendships, the public profile, the
    // invite, the handle, then their own space.
    for (const f of (await getDocs(collection(db, 'publicProfiles/' + uid + '/friends'))).docs) {
      await deleteDoc(doc(db, 'publicProfiles/' + f.id + '/friends/' + uid));
      await deleteDoc(f.ref);
    }
    for (const f of (await getDocs(query(collection(db, 'friendships'), where('users', 'array-contains', uid)))).docs) {
      await deleteDoc(f.ref);
    }
    await deleteDoc(doc(db, 'publicProfiles/' + uid));
    await deleteDoc(doc(db, 'presence/' + uid));
    await deleteDoc(doc(db, 'invites/' + uid));
    for (const h of handles) await deleteDoc(doc(db, 'usernames/' + h));
    for (const name of ['meta', 'tasks', 'habitDays', 'photos', 'collages', 'likes', 'hidden', 'sessions', 'devices']) {
      for (const d of (await getDocs(collection(db, 'users/' + uid + '/' + name))).docs) await deleteDoc(d.ref);
    }
    await deleteDoc(doc(db, 'users/' + uid));
  }

  /// AccountCascade._storage, as a client: the chosen profile photo by its
  /// name (gone already is not a failure), then the sweep of every prefix
  /// the account owns.
  async function sweepFiles(bucket, uid) {
    try {
      await bucket.ref('users/' + uid + '/profile/photo.jpg').delete();
    } catch (e) {
      if (e.code !== 'storage/object-not-found') throw e;
    }
    for (const prefix of ['photos', 'posts', 'profile']) {
      const listing = await bucket.ref('users/' + uid + '/' + prefix).listAll();
      for (const item of listing.items) await item.delete();
    }
  }

  async function profilePhotoExists(uid) {
    let exists = true;
    await env.withSecurityRulesDisabled(async (ctx) => {
      try {
        await ctx.storage().ref('users/' + uid + '/profile/photo.jpg').getMetadata();
      } catch (e) {
        exists = false;
      }
    });
    return exists;
  }

  it('takes the chosen profile photo with it, and leaves the friend\'s', async () => {
    const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xd9]);
    const meta = { contentType: 'image/jpeg' };
    await assertSucceeds(env.authenticatedContext(ME).storage().ref('users/' + ME + '/profile/photo.jpg').put(jpeg, meta));
    await assertSucceeds(env.authenticatedContext(FRIEND).storage().ref('users/' + FRIEND + '/profile/photo.jpg').put(jpeg, meta));
    assert.equal(await profilePhotoExists(ME), true);
    // Nobody else may sweep them.
    await assertFails(sweepFiles(env.authenticatedContext(FRIEND).storage(), ME));
    assert.equal(await profilePhotoExists(ME), true);

    await assertSucceeds(runCascade(as(ME), ME));
    await assertSucceeds(sweepFiles(env.authenticatedContext(ME).storage(), ME));
    assert.equal(await profilePhotoExists(ME), false, 'their profile photo should be gone');
    assert.equal(await profilePhotoExists(FRIEND), true, 'not theirs to take');
    // And again, over nothing: still no failure.
    await assertSucceeds(sweepFiles(env.authenticatedContext(ME).storage(), ME));
  });

  it('leaves nothing of theirs, and the counters right', async () => {
    await assertSucceeds(runCascade(as(ME), ME));
    await seed(async (db) => {
      // Theirs, gone.
      for (const path of [
        'users/' + ME, 'users/' + ME + '/meta/profile', 'users/' + ME + '/tasks/t1',
        'users/' + ME + '/devices/tok-me',
        'usernames/ada', 'usernames/ada_was', 'publicProfiles/' + ME, 'publicProfiles/' + ME + '/friends/' + FRIEND,
        'publicProfiles/' + FRIEND + '/friends/' + ME, 'friendships/' + pairId(ME, FRIEND),
        'invites/' + ME, 'presence/' + ME, 'posts/mine', 'posts/mine/likes/' + FRIEND, 'posts/mine/comments/theirs',
        'users/' + FRIEND + '/likes/mine', 'posts/theirs/likes/' + ME, 'users/' + ME + '/likes/theirs',
        'posts/theirs/comments/by-me', 'notifications/' + ME + '/items/n3',
        'notifications/' + FRIEND + '/items/n1', 'notifications/' + OTHER + '/items/n2',
      ]) {
        assert.equal((await getDoc(doc(db, path))).exists(), false, path + ' should be gone');
      }
      // The friend's own things, untouched, and their counts put right.
      const theirs = await getDoc(doc(db, 'posts/theirs'));
      assert.equal(theirs.exists(), true);
      assert.equal(theirs.get('likeCount'), 0, 'the like came off the count');
      assert.equal(theirs.get('commentCount'), 0, 'and so did the comment');
      assert.equal((await getDocs(collection(db, 'posts/theirs/likes'))).size, 0);
      assert.equal((await getDocs(collection(db, 'posts/theirs/comments'))).size, 0);
      assert.equal((await getDoc(doc(db, 'notifications/' + OTHER + '/items/n4'))).exists(), true, 'not theirs to take');
      assert.equal((await getDoc(doc(db, 'presence/' + FRIEND))).exists(), true, 'the friend\'s session is theirs');
      assert.equal((await getDoc(doc(db, 'usernames/cass'))).get('uid'), FRIEND, 'not theirs to give back');
    });
  });

  it('run again over a finished account, and nothing moves', async () => {
    await assertSucceeds(runCascade(as(ME), ME));
    await assertSucceeds(runCascade(as(ME), ME));
    await seed(async (db) => {
      const theirs = await getDoc(doc(db, 'posts/theirs'));
      assert.equal(theirs.get('likeCount'), 0, 'never twice');
      assert.equal(theirs.get('commentCount'), 0);
    });
  });

  it('nobody can run it over somebody else', async () => {
    await assertFails(runCascade(as(FRIEND), ME));
  });
});

/**
 * Storage. The share job writes every file of a post under the post's id —
 * `users/{uid}/posts/{postId}/0.jpg`, `cover.jpg`, `thumb.jpg` — which is one
 * segment deeper than the posts of old, `users/{uid}/posts/{file}`. A match
 * on `{file}` is ONE segment: it never matched the new paths, every upload
 * was refused as unauthorized, and no post could be shared. These tests put
 * the job's exact paths, as the job does.
 */
describe('storage: the profile photo', () => {
  const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xd9]);
  const meta = { contentType: 'image/jpeg' };
  const path = (uid) => 'users/' + uid + '/profile/photo.jpg';
  function bucket(uid) { return env.authenticatedContext(uid).storage(); }

  beforeEach(async () => {
    await env.clearStorage();
  });

  it('the owner may put it there, replace it and take it down', async () => {
    await assertSucceeds(bucket(A).ref(path(A)).put(jpeg, meta));
    await assertSucceeds(bucket(A).ref(path(A)).put(jpeg, meta));
    await assertSucceeds(bucket(A).ref(path(A)).delete());
  });

  it('anyone signed in may read someone else\'s, a stranger included', async () => {
    await assertSucceeds(bucket(A).ref(path(A)).put(jpeg, meta));
    await assertSucceeds(bucket(C).ref(path(A)).getDownloadURL());
    await assertSucceeds(bucket(B).ref(path(A)).getMetadata());
  });

  it('nobody signed out may read it', async () => {
    await assertSucceeds(bucket(A).ref(path(A)).put(jpeg, meta));
    await assertFails(env.unauthenticatedContext().storage().ref(path(A)).getDownloadURL());
  });

  it('a stranger may neither put one there nor take it down', async () => {
    await assertFails(bucket(B).ref(path(A)).put(jpeg, meta));
    await assertSucceeds(bucket(A).ref(path(A)).put(jpeg, meta));
    await assertFails(bucket(B).ref(path(A)).put(jpeg, meta));
    await assertFails(bucket(B).ref(path(A)).delete());
    await assertFails(env.unauthenticatedContext().storage().ref(path(A)).put(jpeg, meta));
  });

  it('only an image, and only by that one name', async () => {
    await assertFails(bucket(A).ref(path(A)).put(jpeg, { contentType: 'text/plain' }));
    await assertFails(bucket(A).ref('users/' + A + '/profile/other.jpg').put(jpeg, meta));
  });

  it('the private photos stay private beside it', async () => {
    await assertSucceeds(bucket(A).ref('users/' + A + '/photos/t_1.jpg').put(jpeg, meta));
    await assertFails(bucket(B).ref('users/' + A + '/photos/t_1.jpg').getDownloadURL());
  });
});

describe('storage: the share job\'s paths', () => {
  const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xd9]);
  const meta = { contentType: 'image/jpeg' };
  function bucket(uid) { return env.authenticatedContext(uid).storage(); }

  it('the author may put a post\'s photos, cover and thumbnail under the post\'s id', async () => {
    const s = bucket(A);
    for (const name of ['0.jpg', '1.jpg', 'cover.jpg', 'thumb.jpg']) {
      await assertSucceeds(s.ref(`users/${A}/posts/post1/${name}`).put(jpeg, meta));
    }
  });

  it('a post\'s files are readable to anyone signed in, and to nobody who is not', async () => {
    await assertSucceeds(bucket(A).ref(`users/${A}/posts/read1/0.jpg`).put(jpeg, meta));
    await assertSucceeds(bucket(B).ref(`users/${A}/posts/read1/0.jpg`).getDownloadURL());
    await assertFails(env.unauthenticatedContext().storage().ref(`users/${A}/posts/read1/0.jpg`).getDownloadURL());
  });

  it('nobody else may write into someone\'s post space', async () => {
    await assertFails(bucket(B).ref(`users/${A}/posts/post2/0.jpg`).put(jpeg, meta));
    await assertFails(bucket(B).ref(`users/${A}/posts/post2/cover.jpg`).put(jpeg, meta));
  });

  it('a file that is not an image is refused', async () => {
    await assertFails(bucket(A).ref(`users/${A}/posts/post3/0.jpg`).put(jpeg, { contentType: 'text/plain' }));
  });

  it('the author may take a post\'s files down; nobody else may', async () => {
    await assertSucceeds(bucket(A).ref(`users/${A}/posts/del1/0.jpg`).put(jpeg, meta));
    await assertFails(bucket(B).ref(`users/${A}/posts/del1/0.jpg`).delete());
    await assertSucceeds(bucket(A).ref(`users/${A}/posts/del1/0.jpg`).delete());
  });

  it('a post from before, at the flat path, still reads and still comes down', async () => {
    await assertSucceeds(bucket(A).ref(`users/${A}/posts/old1.jpg`).put(jpeg, meta));
    await assertSucceeds(bucket(B).ref(`users/${A}/posts/old1.jpg`).getDownloadURL());
    await assertSucceeds(bucket(A).ref(`users/${A}/posts/old1.jpg`).delete());
  });

  it('the new shot\'s private copy is the owner\'s alone', async () => {
    await assertSucceeds(bucket(A).ref(`users/${A}/photos/t_1.jpg`).put(jpeg, meta));
    await assertFails(bucket(B).ref(`users/${A}/photos/t_1.jpg`).getDownloadURL());
    await assertFails(bucket(B).ref(`users/${A}/photos/t_2.jpg`).put(jpeg, meta));
  });

  // A post's files are readable to anyone signed in, so their names are
  // too; the private photos are the owner's alone, names included.
  it('the owner may list their posts, each post\'s folder and their private photos — the sweep a leaving account runs; nobody else lists the private photos', async () => {
    await assertSucceeds(bucket(A).ref(`users/${A}/posts/list1/0.jpg`).put(jpeg, meta));
    await assertSucceeds(bucket(A).ref(`users/${A}/photos/t_list.jpg`).put(jpeg, meta));
    const top = await assertSucceeds(bucket(A).ref(`users/${A}/posts`).listAll());
    assert.ok(top.prefixes.some((p) => p.name === 'list1'), 'the post\'s folder is a prefix under posts');
    const inner = await assertSucceeds(bucket(A).ref(`users/${A}/posts/list1`).listAll());
    assert.deepEqual(inner.items.map((i) => i.name), ['0.jpg']);
    await assertSucceeds(bucket(A).ref(`users/${A}/photos`).listAll());
    await assertFails(bucket(B).ref(`users/${A}/photos`).listAll());
  });
});

// ── Build 107 ─────────────────────────────────────────────────────────
//
// Family testers stay on build 107 (commit 796efaa, the session-focus tip
// merged as 5b60847) until the next build passes, so the live rules must
// take everything 107 writes. These replay its write shapes exactly, from
// the code at that commit: ShareJob.document() + createPost (the phone's
// clock as a Timestamp), writePostWithNotices, PostsRepository.setLike /
// addComment / deleteComment / deletePost, AudienceWidener (several
// friends in one arrayUnion) and the block prune (arrayRemove). 107 makes
// no other author edit to a post.
describe('build 107, replayed against these rules', () => {
  const E = 'uid_friend_two';
  const author = { username: 'ann', displayName: 'Ann' };
  const phoneClock = (minutes = 0) => Timestamp.fromMillis(Date.now() + minutes * 60 * 1000);

  // ShareJob.document() at 107, as createPost wrote it.
  const sessionDoc = (createdAt) => ({
    authorUid: A, author, type: 'session', createdAt, caption: 'Range day',
    photos: [{ url: 'https://x/0.jpg', storagePath: 'users/' + A + '/posts/s/0.jpg' }],
    audience: [A, C], likeCount: 0, commentCount: 0, taskName: 'Golf',
    sessionSeconds: 1800, bandSeconds: 5400,
  });
  const milestoneDoc = (createdAt) => ({
    authorUid: A, author, type: 'milestone', createdAt, caption: 'Twenty.',
    photos: [
      { url: 'https://x/0.jpg', storagePath: 'users/' + A + '/posts/m/0.jpg', sessionIndex: 0, framing: { scale: 1.2, dx: 0, dy: 0 } },
      { url: 'https://x/1.jpg', storagePath: 'users/' + A + '/posts/m/1.jpg', sessionIndex: 1 },
    ],
    audience: [A, C], likeCount: 0, commentCount: 0, taskName: 'Golf',
    milestoneHours: 20, totalHours: 20,
    sessions: [{ at: 1000, seconds: 3600, photo: true }, { at: 2000, seconds: 1800, photo: true }],
    unit: 'session',
    coverUrl: 'https://x/cover.jpg', coverStoragePath: 'users/' + A + '/posts/m/cover.jpg',
    thumbUrl: 'https://x/thumb.jpg', thumbStoragePath: 'users/' + A + '/posts/m/thumb.jpg',
  });
  // FirestoreNotificationsWriter.document() at 107.
  const notice = (type, extra) => ({ type, actorUid: extra.actorUid, actorHandle: extra.actorHandle, at: serverTimestamp(), ...extra.fields });

  beforeEach(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      for (const f of [C, E]) {
        await setDoc(doc(db, 'friendships/' + pairId(A, f)), { users: [A, f].sort(), status: 'accepted' });
      }
      await setDoc(doc(db, 'posts/p'), { ...sessionDoc(Timestamp.now()) });
      await setDoc(doc(db, 'posts/old'), { ...sessionDoc(Timestamp.fromMillis(Date.now() - 86400000 * 3)), audience: [A] });
    });
  });

  it('PASS: a session post, the phone\'s clock a few seconds behind', async () => {
    await assertSucceeds(setDoc(doc(as(A), 'posts/s'), sessionDoc(phoneClock(-0.1))));
  });

  it('PASS: a session post at the edges of the window (9 minutes either way)', async () => {
    await assertSucceeds(setDoc(doc(as(A), 'posts/s-behind'), sessionDoc(phoneClock(-9))));
    await assertSucceeds(setDoc(doc(as(A), 'posts/s-ahead'), sessionDoc(phoneClock(9))));
  });

  it('FAIL (expected): a session post stamped just outside the window', async () => {
    await assertFails(setDoc(doc(as(A), 'posts/s-late'), sessionDoc(phoneClock(-11))));
    await assertFails(setDoc(doc(as(A), 'posts/s-early'), sessionDoc(phoneClock(11))));
  });

  it('PASS: a milestone post with its notices, in one batch', async () => {
    const db = as(A);
    const batch = writeBatch(db);
    batch.set(doc(db, 'posts/m'), milestoneDoc(phoneClock(-2)));
    batch.set(doc(db, 'notifications/' + C + '/items/m'), notice('milestone', {
      actorUid: A, actorHandle: 'ann', fields: { postId: 'm', taskName: 'Golf', hours: 20 },
    }));
    await assertSucceeds(batch.commit());
  });

  it('PASS: like, then unlike — the mirror, the copy, the count and the notice', async () => {
    const db = as(C);
    const like = writeBatch(db);
    like.set(doc(db, 'users/' + C + '/likes/p'), { createdAt: serverTimestamp() });
    like.set(doc(db, 'posts/p/likes/' + C), { at: serverTimestamp() });
    like.update(doc(db, 'posts/p'), { likeCount: increment(1) });
    like.set(doc(db, 'notifications/' + A + '/items/n1'), notice('like', {
      actorUid: C, actorHandle: 'cass', fields: { postId: 'p' },
    }));
    await assertSucceeds(like.commit());
    const unlike = writeBatch(db);
    unlike.delete(doc(db, 'users/' + C + '/likes/p'));
    unlike.delete(doc(db, 'posts/p/likes/' + C));
    unlike.update(doc(db, 'posts/p'), { likeCount: increment(-1) });
    await assertSucceeds(unlike.commit());
  });

  it('PASS: a comment and a reply to it', async () => {
    const asC = as(C);
    const c = writeBatch(asC);
    c.set(doc(asC, 'posts/p/comments/c1'), {
      authorUid: C, author: { username: 'cass', displayName: 'Cass' }, text: 'Nice', audience: [A, C], createdAt: serverTimestamp(),
    });
    c.update(doc(asC, 'posts/p'), { commentCount: increment(1) });
    c.set(doc(asC, 'notifications/' + A + '/items/n2'), notice('comment', {
      actorUid: C, actorHandle: 'cass', fields: { postId: 'p', commentId: 'c1' },
    }));
    await assertSucceeds(c.commit());

    // The author replies: a reply notice to the comment's writer, and none
    // to themselves.
    const asA = as(A);
    const r = writeBatch(asA);
    r.set(doc(asA, 'posts/p/comments/r1'), {
      authorUid: A, author, text: 'Thanks', audience: [A, C], createdAt: serverTimestamp(), parentId: 'c1',
    });
    r.update(doc(asA, 'posts/p'), { commentCount: increment(1) });
    r.set(doc(asA, 'notifications/' + C + '/items/n3'), notice('reply', {
      actorUid: A, actorHandle: 'ann', fields: { postId: 'p', commentId: 'r1' },
    }));
    await assertSucceeds(r.commit());
  });

  // 107's FriendsRepository: sendRequestTo, accept and recordInvite, each
  // with its notice in the same batch — the shapes the same-write rule
  // must keep taking.
  const request107 = (from, to, fromHandle, toHandle = '') => ({
    users: [from, to].sort(), requestedBy: from, status: 'pending',
    profiles: { [from]: { username: fromHandle, displayName: fromHandle }, [to]: { username: toHandle } },
    createdAt: serverTimestamp(),
  });

  it('PASS: a friend request with its notice (sendRequestTo)', async () => {
    const db = as(A);
    const b = writeBatch(db);
    b.set(doc(db, 'friendships/' + pairId(A, D)), request107(A, D, 'ann', 'dee'));
    b.set(doc(db, 'notifications/' + D + '/items/r107'), notice('request', { actorUid: A, actorHandle: 'ann', fields: {} }));
    await assertSucceeds(b.commit());
  });

  it('PASS: accepting, with both mirror halves and the notice (accept)', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'friendships/' + pairId(A, D)), { ...request107(D, A, 'dee', 'ann'), createdAt: Timestamp.now() });
    });
    const db = as(A);
    const b = writeBatch(db);
    b.update(doc(db, 'friendships/' + pairId(A, D)), {
      status: 'accepted', acceptedAt: serverTimestamp(),
      [`profiles.${A}`]: { username: 'ann', displayName: 'Ann' },
    });
    b.set(doc(db, 'publicProfiles/' + A + '/friends/' + D), { since: serverTimestamp() });
    b.set(doc(db, 'publicProfiles/' + D + '/friends/' + A), { since: serverTimestamp() });
    b.set(doc(db, 'notifications/' + D + '/items/a107'), notice('accepted', { actorUid: A, actorHandle: 'ann', fields: {} }));
    await assertSucceeds(b.commit());
  });

  it('PASS: an invite with its request and notice, and an invite alone where a request already stands (recordInvite)', async () => {
    // The invite rule checks the inviter's handle against usernames.
    await seed(async (db) => { await setDoc(doc(db, 'usernames/ann'), { uid: A }); });
    const asD = as(D);
    const b = writeBatch(asD);
    b.set(doc(asD, 'invites/' + D), { invitedBy: A, invitedByHandle: 'ann', at: serverTimestamp() });
    b.set(doc(asD, 'friendships/' + pairId(A, D)), request107(D, A, 'dee', 'ann'));
    b.set(doc(asD, 'notifications/' + A + '/items/i107'), notice('invite', { actorUid: D, actorHandle: 'dee', fields: {} }));
    await assertSucceeds(b.commit());
    // C is already A's friend: 107 stages no request, only the invite and
    // its notice.
    const asC = as(C);
    const c = writeBatch(asC);
    c.set(doc(asC, 'invites/' + C), { invitedBy: A, invitedByHandle: 'ann', at: serverTimestamp() });
    c.set(doc(asC, 'notifications/' + A + '/items/i107c'), notice('invite', { actorUid: C, actorHandle: 'cass', fields: {} }));
    await assertSucceeds(c.commit());
  });

  // DOCUMENTATION, not a target: 107 keeps this behaviour, and the rules
  // are not loosened for it. Build 113 deletes one comment per write
  // instead — see "deleting a comment and its replies, one per write".
  it('FAIL (documented, unchanged in 107): a reader deleting their comment that has replies', async () => {
    await seed(async (db) => {
      await updateDoc(doc(db, 'posts/p'), { commentCount: 2 });
      await setDoc(doc(db, 'posts/p/comments/c1'), { authorUid: C, audience: [A, C], text: 'Nice', createdAt: Timestamp.now() });
      await setDoc(doc(db, 'posts/p/comments/r1'), { authorUid: A, audience: [A, C], text: 'Thanks', createdAt: Timestamp.now(), parentId: 'c1' });
    });
    const asC = as(C);
    // 107 first looks the replies up with no audience filter, which the
    // rules cannot prove for a reader, so the lookup itself is refused...
    await assertFails(getDocs(query(collection(asC, 'posts/p/comments'), where('parentId', '==', 'c1'))));
    // ...and its one batch moves the count by −(1 + replies), where a
    // reader may move it by one. Refused under the rules live before 112
    // as well.
    const d = writeBatch(asC);
    d.delete(doc(asC, 'posts/p/comments/c1'));
    d.delete(doc(asC, 'posts/p/comments/r1'));
    d.update(doc(asC, 'posts/p'), { commentCount: increment(-2) });
    await assertFails(d.commit());
  });

  it('PASS: deleting a comment with no replies — the batch; FAIL (documented): the reply lookup 107 runs before it', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/p/comments/c1'), { authorUid: C, audience: [A, C], text: 'x', createdAt: Timestamp.now() });
      await updateDoc(doc(db, 'posts/p'), { commentCount: 1 });
    });
    const db = as(C);
    // 107 looks for replies first, with no audience filter. A reader's
    // read rule needs one, so the lookup is refused even when it would
    // find nothing — and 107 never reaches the batch.
    await assertFails(getDocs(query(collection(db, 'posts/p/comments'), where('parentId', '==', 'c1'))));
    const d = writeBatch(db);
    d.delete(doc(db, 'posts/p/comments/c1'));
    d.update(doc(db, 'posts/p'), { commentCount: increment(-1) });
    await assertSucceeds(d.commit());
  });

  it('PASS: the author deletes their own post, the full cascade in 107\'s order', async () => {
    await seed(async (db) => {
      await updateDoc(doc(db, 'posts/p'), { likeCount: 1, commentCount: 2 });
      await setDoc(doc(db, 'users/' + C + '/likes/p'), { createdAt: Timestamp.now() });
      await setDoc(doc(db, 'posts/p/likes/' + C), { at: Timestamp.now() });
      await setDoc(doc(db, 'posts/p/comments/c1'), { authorUid: C, audience: [A, C], text: 'x', createdAt: Timestamp.now() });
      await setDoc(doc(db, 'posts/p/comments/r1'), { authorUid: C, audience: [A, C], text: 'y', createdAt: Timestamp.now(), parentId: 'c1' });
    });
    await assertSucceeds(deletePost(as(A), 'p'));
    await seed(async (db) => {
      assert.equal((await getDoc(doc(db, 'posts/p'))).exists(), false);
      assert.equal((await getDoc(doc(db, 'users/' + C + '/likes/p'))).exists(), false);
    });
  });

  it('PASS: accepting a friend lets that one friend into an older post', async () => {
    await assertSucceeds(updateDoc(doc(as(A), 'posts/old'), { audience: arrayUnion(C) }));
  });

  it('FAIL (expected, documented): 107\'s launch catch-up adding two friends in one write', async () => {
    await assertFails(updateDoc(doc(as(A), 'posts/old'), { audience: arrayUnion(C, E) }));
  });

  it('PASS: blocking takes the person out of my posts and my comments', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/p/comments/mine'), { authorUid: A, audience: [A, C], text: 'x', createdAt: Timestamp.now() });
    });
    const db = as(A);
    const b = writeBatch(db);
    b.update(doc(db, 'posts/p'), { audience: arrayRemove(C) });
    b.update(doc(db, 'posts/p/comments/mine'), { audience: arrayRemove(C) });
    await assertSucceeds(b.commit());
  });

  // Build 107's own photo and milestone writes, which "Your work" adds a
  // postId beside. Its shapes, from 796efaa: PhotosRepository.savePhoto
  // (Photo.toMap), markShared, and the collage's saveAuto / saveEdited /
  // removePhoto (whole-document sets) and setCover (update).
  it('PASS: a photo saved, then tagged shared', async () => {
    const db = as(A);
    const ref = doc(db, 'users/' + A + '/photos/golf_1');
    await assertSucceeds(setDoc(ref, {
      taskId: 'golf', taskName: 'Golf', dayKey: '2026-12-01', timestamp: 1, sessionSeconds: 60,
      photoUrl: 'https://x/1.jpg', storagePath: 'users/' + A + '/photos/golf_1.jpg',
      milestoneHours: null, cumulativeSeconds: 60, sharedAt: null,
    }));
    const b = writeBatch(db);
    b.update(ref, { sharedAt: 1700000000000000 });
    await assertSucceeds(b.commit());
  });

  it('PASS: a collage composed, curated and given its cover', async () => {
    const db = as(A);
    const ref = doc(db, 'users/' + A + '/collages/golf_20');
    const body = (ids, edited) => ({ taskId: 'golf', milestoneHours: 20, photoIds: ids, edited, createdAt: serverTimestamp() });
    await assertSucceeds(setDoc(ref, body(['golf_1', 'golf_2'], false)));
    await assertSucceeds(setDoc(ref, body(['golf_1'], true)));
    await assertSucceeds(updateDoc(ref, { coverUrl: 'https://x/c.jpg', thumbUrl: 'https://x/t.jpg' }));
  });

  it('PASS: 107 rewriting a photo or a collage that already carries a postId', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'users/' + A + '/photos/golf_1'), { taskId: 'golf', timestamp: 1, sharedAt: 5, postId: 'p' });
      await setDoc(doc(db, 'users/' + A + '/collages/golf_20'), { taskId: 'golf', milestoneHours: 20, photoIds: ['golf_1'], edited: false, postId: 'm' });
    });
    const db = as(A);
    await assertSucceeds(updateDoc(doc(db, 'users/' + A + '/photos/golf_1'), { sharedAt: 6 }));
    await assertSucceeds(setDoc(doc(db, 'users/' + A + '/collages/golf_20'), {
      taskId: 'golf', milestoneHours: 20, photoIds: ['golf_1'], edited: true, createdAt: serverTimestamp(),
    }));
  });
});

/// deleteCommentThread, as lib/features/feed/posts_repository.dart has it:
/// the reads first, then one comment per batch, each with its own −1, the
/// replies before the comment they answer. [stopAfter] ends it after that
/// many batches, the way an interruption would.
async function deleteCommentThread(db, uid, postId, commentId, { stopAfter = Infinity } = {}) {
  const postRef = doc(db, 'posts/' + postId);
  const post = await getDoc(postRef);
  if (!post.exists()) return;
  const counts = post.get('commentCount') !== undefined;
  let comment;
  try {
    comment = await getDoc(doc(db, 'posts/' + postId + '/comments/' + commentId));
  } catch (e) {
    if (e.code === 'permission-denied') return; // gone already, to a non-author
    throw e;
  }
  if (!comment.exists()) return;
  const col = collection(db, 'posts/' + postId + '/comments');
  const q = post.get('authorUid') === uid
    ? query(col, where('parentId', '==', commentId))
    : query(col, where('parentId', '==', commentId), where('audience', 'array-contains', uid));
  const replies = (await getDocs(q)).docs;
  let done = 0;
  for (const ref of [...replies.map((r) => r.ref), comment.ref]) {
    if (done++ >= stopAfter) return;
    const batch = writeBatch(db);
    batch.delete(ref);
    if (counts) batch.update(postRef, { commentCount: increment(-1) });
    await batch.commit();
  }
}

describe('deleting a comment and its replies, one per write', () => {
  const E = 'uid_friend_two';
  const aud = [A, C, E];

  /// Post by A; comment c1 by [by]; [replies] replies under it, written
  /// alternately by A and E; and one unrelated comment, so the count
  /// never lands on 0 by luck.
  async function thread({ by = C, replies = 0, counters = true } = {}) {
    await seed(async (db) => {
      await setDoc(doc(db, 'posts/p'), {
        authorUid: A, audience: aud, createdAt: Timestamp.now(),
        ...(counters ? { likeCount: 0, commentCount: 2 + replies } : {}),
      });
      await setDoc(doc(db, 'posts/p/comments/c1'), { authorUid: by, audience: aud, text: 'x', createdAt: Timestamp.now() });
      for (let i = 1; i <= replies; i++) {
        await setDoc(doc(db, 'posts/p/comments/r' + i), {
          authorUid: i % 2 ? A : E, audience: aud, text: 'r', createdAt: Timestamp.now(), parentId: 'c1',
        });
      }
      await setDoc(doc(db, 'posts/p/comments/other'), { authorUid: E, audience: aud, text: 'o', createdAt: Timestamp.now() });
    });
  }

  /// What is left under the post, and the count — which must be the same number.
  async function left() {
    let out;
    await seed(async (db) => {
      const ids = (await getDocs(collection(db, 'posts/p/comments'))).docs.map((d) => d.id).sort();
      out = { ids, count: (await getDoc(doc(db, 'posts/p'))).get('commentCount') };
    });
    return out;
  }

  beforeEach(async () => { await env.clearFirestore(); });

  for (const n of [0, 1, 3]) {
    it(`a friend deletes their own comment with ${n} repl${n === 1 ? 'y' : 'ies'}`, async () => {
      await thread({ replies: n });
      await assertSucceeds(deleteCommentThread(as(C), C, 'p', 'c1'));
      assert.deepEqual(await left(), { ids: ['other'], count: 1 });
    });
  }

  it("the post's author deletes a friend's comment with replies", async () => {
    await thread({ replies: 3 });
    await assertSucceeds(deleteCommentThread(as(A), A, 'p', 'c1'));
    assert.deepEqual(await left(), { ids: ['other'], count: 1 });
  });

  it("the post's author deletes their own comment with replies", async () => {
    await thread({ by: A, replies: 2 });
    await assertSucceeds(deleteCommentThread(as(A), A, 'p', 'c1'));
    assert.deepEqual(await left(), { ids: ['other'], count: 1 });
  });

  it('interrupted half-way, the count matches what is left; run again, it ends exact', async () => {
    await thread({ replies: 3 });
    await assertSucceeds(deleteCommentThread(as(C), C, 'p', 'c1', { stopAfter: 2 }));
    const mid = await left();
    assert.equal(mid.count, mid.ids.length, 'count matches the comments still there');
    assert.equal(mid.ids.length, 3);
    assert.ok(mid.ids.includes('c1'), 'the comment goes last');
    await assertSucceeds(deleteCommentThread(as(C), C, 'p', 'c1'));
    assert.deepEqual(await left(), { ids: ['other'], count: 1 });
    // A third run over a finished thread moves nothing.
    await assertSucceeds(deleteCommentThread(as(C), C, 'p', 'c1'));
    assert.deepEqual(await left(), { ids: ['other'], count: 1 });
  });

  it('interrupted with only the comment left, the retry takes it', async () => {
    await thread({ replies: 1 });
    await assertSucceeds(deleteCommentThread(as(C), C, 'p', 'c1', { stopAfter: 1 }));
    assert.deepEqual(await left(), { ids: ['c1', 'other'], count: 2 });
    await assertSucceeds(deleteCommentThread(as(C), C, 'p', 'c1'));
    assert.deepEqual(await left(), { ids: ['other'], count: 1 });
  });

  it('a reply narrowed away from the friend stays, and stays counted', async () => {
    await thread({ replies: 2 });
    await seed(async (db) => { await updateDoc(doc(db, 'posts/p/comments/r2'), { audience: [A, E] }); });
    await assertSucceeds(deleteCommentThread(as(C), C, 'p', 'c1'));
    assert.deepEqual(await left(), { ids: ['other', 'r2'], count: 2 });
  });

  it('a post from before counters: the comments go, no counter is written', async () => {
    await thread({ replies: 2, counters: false });
    await assertSucceeds(deleteCommentThread(as(C), C, 'p', 'c1'));
    assert.deepEqual(await left(), { ids: ['other'], count: undefined });
  });

  it('a friend may not delete somebody else\'s comment this way', async () => {
    await thread({ by: E, replies: 1 });
    await assertFails(deleteCommentThread(as(C), C, 'p', 'c1'));
    assert.deepEqual(await left(), { ids: ['c1', 'other', 'r1'], count: 3 });
  });

  it('before: the friend\'s reply lookup without the audience filter, and one −(1 + replies) batch, are both refused', async () => {
    await thread({ replies: 1 });
    const db = as(C);
    await assertFails(getDocs(query(collection(db, 'posts/p/comments'), where('parentId', '==', 'c1'))));
    const b = writeBatch(db);
    b.delete(doc(db, 'posts/p/comments/c1'));
    b.delete(doc(db, 'posts/p/comments/r1'));
    b.update(doc(db, 'posts/p'), { commentCount: increment(-2) });
    await assertFails(b.commit());
    assert.deepEqual(await left(), { ids: ['c1', 'other', 'r1'], count: 3 });
  });
});

describe("a share's postId, on the owner's own photo and collage", () => {
  beforeEach(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'users/' + A + '/photos/golf_1'), { taskId: 'golf', taskName: 'Golf', timestamp: 1, sharedAt: null });
      await setDoc(doc(db, 'users/' + A + '/collages/golf_20'), { taskId: 'golf', milestoneHours: 20, photoIds: ['golf_1'], edited: false });
    });
  });

  it('the owner writes it beside sharedAt, and on the collage beside the cover', async () => {
    const db = as(A);
    const b = writeBatch(db);
    b.update(doc(db, 'users/' + A + '/photos/golf_1'), { sharedAt: 7, postId: 'p1' });
    await assertSucceeds(b.commit());
    await assertSucceeds(updateDoc(doc(db, 'users/' + A + '/collages/golf_20'), { coverUrl: 'c', thumbUrl: 't', postId: 'm1' }));
    // Cleared quietly when the post has gone.
    await assertSucceeds(updateDoc(doc(db, 'users/' + A + '/photos/golf_1'), { postId: deleteField() }));
  });

  it('nobody else can write it — a friend, a stranger, or nobody signed in', async () => {
    for (const db of [as(C), as(D), env.unauthenticatedContext().firestore()]) {
      await assertFails(updateDoc(doc(db, 'users/' + A + '/photos/golf_1'), { postId: 'forged' }));
      await assertFails(updateDoc(doc(db, 'users/' + A + '/collages/golf_20'), { postId: 'forged' }));
      await assertFails(setDoc(doc(db, 'users/' + A + '/photos/golf_2'), { taskId: 'golf', postId: 'forged' }));
    }
  });
});

describe('"Your work": the author reading their own posts and the comments under them', () => {
  beforeEach(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      for (const f of [C]) {
        await setDoc(doc(db, 'friendships/' + pairId(A, f)), { users: [A, f].sort(), status: 'accepted' });
      }
      await setDoc(doc(db, 'posts/s1'), { authorUid: A, audience: [A, C], type: 'session', taskName: 'Golf', createdAt: Timestamp.fromMillis(Date.now() - 86400000 * 30) });
      await setDoc(doc(db, 'posts/m1'), { authorUid: A, audience: [A], type: 'milestone', taskName: 'Golf', milestoneHours: 20, createdAt: Timestamp.now() });
      await setDoc(doc(db, 'posts/other'), { authorUid: C, audience: [A, C], type: 'session', taskName: 'Chess', createdAt: Timestamp.now() });
      await setDoc(doc(db, 'posts/s1/comments/c1'), { authorUid: C, audience: [A, C], text: 'nice', createdAt: Timestamp.now() });
      // A comment its writer narrowed away from the author.
      await setDoc(doc(db, 'posts/s1/comments/c2'), { authorUid: C, audience: [C], text: 'aside', createdAt: Timestamp.now() });
    });
  });

  it('one of their posts by id, a month old, after it has left Posts', async () => {
    await assertSucceeds(getDoc(doc(as(A), 'posts/s1')));
    await assertSucceeds(getDoc(doc(as(A), 'posts/m1')));
  });

  it("a post that has gone is refused, which the app reads as deleted", async () => {
    await seed(async (db) => { await deleteDoc(doc(db, 'posts/s1')); });
    // A missing post: the rule reads resource.data, which is null, so the
    // read is REFUSED rather than answered "not there". The app takes a
    // refused read of its own link as a deleted post.
    await assertFails(getDoc(doc(as(A), 'posts/s1')));
  });

  it('every post of theirs, by the backfill and the page: authorUid + audience contains me, newest first', async () => {
    const q = query(collection(as(A), 'posts'), where('authorUid', '==', A), where('audience', 'array-contains', A), orderBy('createdAt', 'desc'));
    const snap = await assertSucceeds(getDocs(q));
    assert.deepEqual(snap.docs.map((d) => d.id).sort(), ['m1', 's1']);
  });

  it('the comments under their post: the latest two, and all of them in the sheet', async () => {
    const col = collection(as(A), 'posts/s1/comments');
    await assertSucceeds(getDocs(query(col, where('audience', 'array-contains', A), orderBy('createdAt'))));
    const all = await assertSucceeds(getDocs(query(col, orderBy('createdAt', 'desc'), limit(2))));
    assert.equal(all.size, 2);
  });

  it('nobody else reads them that way', async () => {
    const q = query(collection(as(D), 'posts'), where('authorUid', '==', A), where('audience', 'array-contains', D));
    const snap = await assertSucceeds(getDocs(q));
    assert.equal(snap.size, 0);
    await assertFails(getDoc(doc(as(D), 'posts/s1')));
    await assertFails(getDocs(query(collection(as(D), 'posts/s1/comments'), orderBy('createdAt'))));
  });
});

describe('push: this phone\'s token and the setting, under the owner-only rule as it is', () => {
  const tok = 'fcm-token:APA91b-abc';
  beforeEach(async () => { await env.clearFirestore(); });

  it('the owner writes, refreshes, reads and removes their own device token', async () => {
    const db = as(A);
    const ref = doc(db, 'users/' + A + '/devices/' + tok);
    await assertSucceeds(setDoc(ref, { platform: 'ios', createdAt: serverTimestamp(), updatedAt: serverTimestamp() }));
    await assertSucceeds(updateDoc(ref, { updatedAt: serverTimestamp() }));
    await assertSucceeds(getDoc(ref));
    await assertSucceeds(getDocs(collection(db, 'users/' + A + '/devices')));
    await assertSucceeds(deleteDoc(ref));
  });

  it('and their pushEnabled setting, beside showInSession', async () => {
    const ref = doc(as(A), 'users/' + A + '/meta/settings');
    await assertSucceeds(setDoc(ref, { showInSession: true }));
    await assertSucceeds(setDoc(ref, { pushEnabled: false }, { merge: true }));
  });

  it('nobody else reads, lists, writes or removes them — a friend, a stranger, nobody signed in', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'users/' + A + '/devices/' + tok), { platform: 'ios' });
      await setDoc(doc(db, 'users/' + A + '/meta/settings'), { pushEnabled: true });
    });
    for (const db of [as(C), as(D), env.unauthenticatedContext().firestore()]) {
      await assertFails(getDoc(doc(db, 'users/' + A + '/devices/' + tok)));
      await assertFails(getDocs(collection(db, 'users/' + A + '/devices')));
      await assertFails(setDoc(doc(db, 'users/' + A + '/devices/planted'), { platform: 'ios' }));
      await assertFails(deleteDoc(doc(db, 'users/' + A + '/devices/' + tok)));
      await assertFails(setDoc(doc(db, 'users/' + A + '/meta/settings'), { pushEnabled: false }, { merge: true }));
    }
  });

  it('the server\'s own records are nobody\'s on the client', async () => {
    for (const db of [as(A), as(C)]) {
      await assertFails(getDoc(doc(db, 'pushReceipts/' + A + '_n1')));
      await assertFails(setDoc(doc(db, 'pushReceipts/' + A + '_n1'), { at: 1 }));
    }
  });

  // The push ledger: one-push-per-event records and the friend-request
  // limits. Server-only: no client reads it (it would show who asked whom),
  // writes it (a limit you could reset is no limit) or deletes it.
  it('the push ledger: no client reads, lists, writes or deletes it, its subject included', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, '_pushLedger/ev_' + A + '_request_x'), { at: Timestamp.now(), expiresAt: Timestamp.now() });
      await setDoc(doc(db, '_pushLedger/rate_' + C), { sent: [Timestamp.now()], expiresAt: Timestamp.now() });
    });
    for (const db of [as(A), as(C), as(D), env.unauthenticatedContext().firestore()]) {
      await assertFails(getDoc(doc(db, '_pushLedger/ev_' + A + '_request_x')));
      await assertFails(getDoc(doc(db, '_pushLedger/rate_' + C)));
      await assertFails(getDocs(collection(db, '_pushLedger')));
      await assertFails(setDoc(doc(db, '_pushLedger/rate_' + C), { sent: [] }));
      await assertFails(deleteDoc(doc(db, '_pushLedger/rate_' + C)));
      await assertFails(setDoc(doc(db, '_pushLedger/new'), { at: 1 }));
    }
  });
});

describe('a notice\'s sender, for the push it may cause', () => {
  beforeEach(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), { users: [A, C].sort(), requestedBy: C, status: 'accepted' });
      await setDoc(doc(db, 'posts/p'), { authorUid: A, audience: [A, C], createdAt: Timestamp.now() });
    });
  });

  it('a notice whose actorUid is not the writer is refused, for every type', async () => {
    const db = as(C);
    const forged = [
      { type: 'comment', postId: 'p', commentId: 'c1' },
      { type: 'reply', postId: 'p', commentId: 'c1' },
      { type: 'milestone', postId: 'p', taskName: 'Golf', hours: 20 },
      { type: 'like', postId: 'p' },
      { type: 'accepted' },
      { type: 'request' },
      { type: 'invite' },
    ];
    for (const f of forged) {
      await assertFails(setDoc(doc(db, 'notifications/' + A + '/items/x-' + f.type), {
        ...f, actorUid: E_UID, actorHandle: 'someone', at: serverTimestamp(),
      }));
    }
  });

  it('the same notice as its own writer is accepted — and its handle is whatever the writer typed, which is why the push never reads it', async () => {
    const db = as(C);
    const b = writeBatch(db);
    b.set(doc(db, 'posts/p/comments/c1'), { authorUid: C, text: 'hi', audience: [A, C], createdAt: serverTimestamp() });
    b.set(doc(db, 'notifications/' + A + '/items/ok'), {
      type: 'comment', postId: 'p', commentId: 'c1', actorUid: C, actorHandle: '@apple_support', at: serverTimestamp(),
    });
    await assertSucceeds(b.commit());
  });
});

// ── A notice lands only with its event ────────────────────────────────
//
// Every notice can become a push. Written with what it announces it is
// accepted (the "notifications" and 107 groups above); written again on its
// own afterwards — the spam case — it is refused, for every type.
describe('a notice lands only with its event', () => {
  const n = (type, extra = {}) => ({ type, actorUid: A, actorHandle: 'ann', at: serverTimestamp(), ...extra });
  const note = (db, to, id, body) => doc(db, 'notifications/' + to + '/items/' + id);

  beforeEach(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), { users: [A, C].sort(), requestedBy: C, status: 'accepted' });
      await setDoc(doc(db, 'friendships/' + pairId(A, D)), { users: [A, D].sort(), requestedBy: A, status: 'pending' });
      await setDoc(doc(db, 'invites/' + A), { invitedBy: C, invitedByHandle: 'cass', at: Timestamp.now() });
      await setDoc(doc(db, 'posts/p'), { authorUid: C, type: 'session', audience: [A, C], createdAt: Timestamp.now() });
      await setDoc(doc(db, 'posts/p/likes/' + A), { at: Timestamp.now() });
      await setDoc(doc(db, 'posts/p/comments/c1'), { authorUid: A, text: 'hi', audience: [A, C], createdAt: Timestamp.now() });
      await setDoc(doc(db, 'posts/m'), { authorUid: A, type: 'milestone', audience: [A, C], createdAt: Timestamp.now() });
    });
  });

  it('a request notice off a request already standing: refused', async () => {
    await assertFails(setDoc(note(as(A), D, 'x'), n('request')));
  });

  it('an acceptance notice off a friendship already accepted: refused', async () => {
    await assertFails(setDoc(note(as(A), C, 'x'), n('accepted')));
  });

  it('an invite notice off an invite already recorded: refused', async () => {
    await assertFails(setDoc(note(as(A), C, 'x'), n('invite')));
  });

  it('a like notice off a like already there: refused', async () => {
    await assertFails(setDoc(note(as(A), C, 'x'), n('like', { postId: 'p' })));
  });

  it('a comment or reply notice off a comment already there: refused', async () => {
    await assertFails(setDoc(note(as(A), C, 'x'), n('comment', { postId: 'p', commentId: 'c1' })));
    await assertFails(setDoc(note(as(A), C, 'y'), n('reply', { postId: 'p', commentId: 'c1' })));
  });

  it('a milestone notice off a post already there: refused', async () => {
    await assertFails(setDoc(note(as(A), C, 'x'), n('milestone', { postId: 'm', taskName: 'Golf', hours: 20 })));
  });

  it('a notice naming somebody else\'s new comment, or a new post that is not a milestone: refused', async () => {
    // C writes a comment; A, in the same batch, cannot announce it as theirs.
    // (A batch is one user's — so the comment here is A's own, and the
    // notice names a different, absent comment.)
    const db = as(A);
    const b = writeBatch(db);
    b.set(doc(db, 'posts/p/comments/c2'), { authorUid: A, text: 'x', audience: [A, C], createdAt: serverTimestamp() });
    b.set(note(db, C, 'x'), n('comment', { postId: 'p', commentId: 'c-other' }));
    await assertFails(b.commit());
    const s = writeBatch(db);
    s.set(doc(db, 'posts/s2'), { authorUid: A, type: 'session', audience: [A, C], createdAt: serverTimestamp() });
    s.set(note(db, C, 'y'), n('milestone', { postId: 's2', taskName: 'Golf', hours: 20 }));
    await assertFails(s.commit());
  });

  it('a re-request after a decline is a new request, and its notice lands with it', async () => {
    // D declines: the pending request is deleted.
    await assertSucceeds(deleteDoc(doc(as(D), 'friendships/' + pairId(A, D))));
    const db = as(A);
    const b = writeBatch(db);
    b.set(doc(db, 'friendships/' + pairId(A, D)), { users: [A, D].sort(), requestedBy: A, status: 'pending', createdAt: serverTimestamp() });
    b.set(note(db, D, 'again'), n('request'));
    await assertSucceeds(b.commit());
    // And once it stands, the notice cannot be sent again on its own.
    await assertFails(setDoc(note(as(A), D, 'again2'), n('request')));
  });

  // From 116 the app writes a milestone post ALONE and the server writes
  // its notices, so posting works for any number of friends. 107 still
  // writes post + notices in one batch; Firestore allows 20 document
  // lookups per write, each notice costs one (its friendship) and the
  // same-write check one more (the post), so that batch fits 19 friends.
  const friendsOf = (count) => Array.from({ length: count }, (_, i) => 'uid_f' + String(i).padStart(3, '0'));
  const seedFriends = (friends) => seed(async (db) => {
    for (const f of friends) {
      await setDoc(doc(db, 'friendships/' + pairId(A, f)), { users: [A, f].sort(), requestedBy: A, status: 'accepted' });
    }
  });

  for (const count of [0, 1, 25, 200]) {
    it(`116: a milestone post alone, ${count} friends in its audience, lands`, async () => {
      const friends = friendsOf(count);
      await seedFriends(friends);
      await assertSucceeds(setDoc(doc(as(A), 'posts/solo' + count), {
        authorUid: A, type: 'milestone', audience: [A, ...friends], createdAt: serverTimestamp(),
      }));
    });
  }

  it('107: a milestone post with its notices in one batch lands at 18 friends', async () => {
    const friends = friendsOf(18);
    await seedFriends(friends);
    const db = as(A);
    const b = writeBatch(db);
    b.set(doc(db, 'posts/m18'), { authorUid: A, type: 'milestone', audience: [A, ...friends], createdAt: serverTimestamp() });
    for (const f of friends) b.set(note(db, f, 'm18'), n('milestone', { postId: 'm18', taskName: 'Golf', hours: 20 }));
    await assertSucceeds(b.commit());
  });

  it('107: the same batch at 20 friends is refused (documented: the lookup limit)', async () => {
    const friends = friendsOf(20);
    await seedFriends(friends);
    const db = as(A);
    const b = writeBatch(db);
    b.set(doc(db, 'posts/m20'), { authorUid: A, type: 'milestone', audience: [A, ...friends], createdAt: serverTimestamp() });
    for (const f of friends) b.set(note(db, f, 'm20'), n('milestone', { postId: 'm20', taskName: 'Golf', hours: 20 }));
    await assertFails(b.commit());
  });
});

/** [list] in runs of [n] — how the app sends anything the rules count. */
function chunksOf(list, n) {
  const out = [];
  for (let i = 0; i < list.length; i += n) out.push(list.slice(i, i + n));
  return out;
}

describe('comments follow their post, 19 to a write — AudienceWidener', () => {
  /**
   * Audit of build 117, #21. Setting a comment to its post's audience makes
   * the rules read that post, and one write may read 20 documents. The app
   * sent every comment in one batch, so anybody with 21 comments to update
   * was refused whole — on every launch, silently. And one post the
   * commenter could no longer read threw before a single write went out.
   * These are the reads and writes AudienceWidener makes now.
   */
  const N = 45;

  beforeEach(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      for (let i = 0; i < N; i++) {
        // A's posts, which have since let C in; B's comments have not followed.
        await setDoc(doc(db, `posts/p${i}`), {
          authorUid: A, type: 'session', audience: [A, B, C], commentCount: 1, createdAt: i,
        });
        await setDoc(doc(db, `posts/p${i}/comments/c`), {
          authorUid: B, text: 'x', audience: [A, B],
        });
      }
    });
  });

  /** FirestoreWidenableAudiences.myComments + audienceOf, as B. */
  async function followable(db) {
    const mine = await assertSucceeds(getDocs(query(
      collectionGroup(db, 'comments'), where('authorUid', '==', B),
    )));
    const updates = [];
    for (const d of mine.docs) {
      const post = await getDoc(d.ref.parent.parent);
      updates.push([d.ref.path, post.data().audience]);
    }
    return updates;
  }

  it('the old way — 21 in one batch — is refused whole', async () => {
    const db = as(B);
    const b = writeBatch(db);
    for (let i = 0; i < 21; i++) b.update(doc(db, `posts/p${i}/comments/c`), { audience: [A, B, C] });
    await assertFails(b.commit());
  });

  it('19 at a time, all 45 land, and the late arrival reads them', async () => {
    const db = as(B);
    const updates = await followable(db);
    assert.equal(updates.length, N);
    for (const chunk of chunksOf(updates, 19)) {
      const b = writeBatch(db);
      for (const [path, audience] of chunk) b.update(doc(db, path), { audience });
      await assertSucceeds(b.commit());
    }
    const seen = await assertSucceeds(getDocs(query(
      collection(as(C), `posts/p${N - 1}/comments`), where('audience', 'array-contains', C),
    )));
    assert.equal(seen.size, 1);
  });

  it('a post its author took me out of cannot be read — and its neighbours still land', async () => {
    // A unfriended B and pruned: B is out of p1, and can no longer read it.
    await seed(async (db) => {
      await updateDoc(doc(db, 'posts/p1'), { audience: [A, C] });
    });
    const db = as(B);
    await assertFails(getDoc(doc(db, 'posts/p1')));
    const b = writeBatch(db);
    for (const i of [0, 2, 3]) b.update(doc(db, `posts/p${i}/comments/c`), { audience: [A, B, C] });
    await assertSucceeds(b.commit());
  });

  it('one comment the rules refuse takes its batch with it; one at a time, only itself', async () => {
    // p1 changed between the read and the write: [A, B, C] is no longer it.
    await seed(async (db) => {
      await updateDoc(doc(db, 'posts/p1'), { audience: [A, B] });
    });
    const db = as(B);
    const b = writeBatch(db);
    for (const i of [0, 1, 2]) b.update(doc(db, `posts/p${i}/comments/c`), { audience: [A, B, C] });
    await assertFails(b.commit());
    await assertSucceeds(updateDoc(doc(db, 'posts/p0/comments/c'), { audience: [A, B, C] }));
    await assertFails(updateDoc(doc(db, 'posts/p1/comments/c'), { audience: [A, B, C] }));
    await assertSucceeds(updateDoc(doc(db, 'posts/p2/comments/c'), { audience: [A, B, C] }));
  });

  it('posts are not held to 19: one new friend into all 45 reads one friendship', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'friendships/' + pairId(A, D)), {
        users: [A, D].sort(), requestedBy: A, status: 'accepted',
      });
    });
    const db = as(A);
    const b = writeBatch(db);
    for (let i = 0; i < N; i++) b.update(doc(db, `posts/p${i}`), { audience: arrayUnion(D) });
    await assertSucceeds(b.commit());
  });
});

describe('the one who was unfriended prunes too — AudienceReconciler on a lost friend', () => {
  /**
   * Audit of build 117, #22. A unfriends B: A's client pruned B out of A's
   * posts, and nothing ever took A out of B's — so the one who walked away
   * kept reading the other's old posts. B's client now sees its friend list
   * has lost A (at launch, from the list it saved, or live) and prunes its
   * own. Every read and write here is B's own; no rule had to change.
   */
  const M = 30;

  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      for (const [x, y] of [[A, B], [B, C], [A, C]]) {
        await setDoc(doc(db, 'friendships/' + pairId(x, y)), {
          users: [x, y].sort(), requestedBy: x, status: 'accepted',
        });
        await setDoc(doc(db, `publicProfiles/${x}/friends/${y}`), { since: 1 });
        await setDoc(doc(db, `publicProfiles/${y}/friends/${x}`), { since: 1 });
      }
      await setDoc(doc(db, 'posts/aPost'), {
        authorUid: A, type: 'session', audience: [A, B, C], createdAt: 1, commentCount: 1,
      });
      await setDoc(doc(db, 'posts/aPost/comments/bc'), { authorUid: B, text: 'b', audience: [A, B, C] });
      await setDoc(doc(db, 'posts/bPost'), {
        authorUid: B, type: 'session', audience: [B, A, C], createdAt: 2, commentCount: 0,
      });
      // B's comments under C's posts — a mutual friend, whose posts still reach A.
      for (let i = 0; i < M; i++) {
        await setDoc(doc(db, `posts/c${i}`), {
          authorUid: C, type: 'session', audience: [C, A, B], createdAt: 10 + i, commentCount: 1,
        });
        await setDoc(doc(db, `posts/c${i}/comments/bc`), { authorUid: B, text: 'b', audience: [C, A, B] });
      }
    });
  });

  const postsOfBAsSeenBy = (uid) => getDocs(query(
    collection(as(uid), 'posts'),
    where('authorUid', '==', B), where('audience', 'array-contains', uid), orderBy('createdAt', 'desc'),
  ));

  it('A unfriends B and prunes its own — FriendsRepository.remove + ContentPruner', async () => {
    const db = as(A);
    const b = writeBatch(db);
    b.delete(doc(db, 'friendships/' + pairId(A, B)));
    b.delete(doc(db, `publicProfiles/${A}/friends/${B}`));
    b.delete(doc(db, `publicProfiles/${B}/friends/${A}`));
    await assertSucceeds(b.commit());
    await assertSucceeds(updateDoc(doc(db, 'posts/aPost'), { audience: arrayRemove(B) }));
  });

  it('the hole: until B\'s client acts, A still reads B\'s post', async () => {
    await assertSucceeds(getDoc(doc(as(A), 'posts/bPost')));
    assert.equal((await assertSucceeds(postsOfBAsSeenBy(A))).size, 1);
  });

  it('B\'s client confirms its friend list with the server, finds its own, and takes A out', async () => {
    const db = as(B);
    // FriendsRepository.confirmedFriendUids.
    const mine = await assertSucceeds(getDocs(query(
      collection(db, 'friendships'), where('users', 'array-contains', B),
    )));
    const friends = mine.docs.filter((d) => d.data().status === 'accepted')
      .flatMap((d) => d.data().users).filter((u) => u !== B);
    assert.deepEqual(friends, [C], 'A is gone from the list: the loss');

    // FirestoreAudiences.mine().
    const posts = await assertSucceeds(getDocs(query(
      collection(db, 'posts'),
      where('authorUid', '==', B), where('audience', 'array-contains', B), orderBy('createdAt', 'desc'),
    )));
    const comments = await assertSucceeds(getDocs(query(
      collectionGroup(db, 'comments'), where('authorUid', '==', B),
    )));
    const paths = [...posts.docs, ...comments.docs].map((d) => d.ref.path);
    // 1 post, the comment under A's post (which B can no longer read), and
    // 30 comments under 30 different posts.
    assert.equal(paths.length, 1 + 1 + M);

    // FirestoreAudiences.removeFrom: ONE batch. Narrowing reads no other
    // document, so the 20-document limit does not come into it.
    const b = writeBatch(db);
    for (const path of paths) b.update(doc(db, path), { audience: arrayRemove(A) });
    await assertSucceeds(b.commit());
  });

  it('after: A gets a shorter list, not an error — and cannot get the post by name', async () => {
    assert.equal((await assertSucceeds(postsOfBAsSeenBy(A))).size, 0);
    await assertFails(getDoc(doc(as(A), 'posts/bPost')));
  });

  it('C, still a friend, lost nothing', async () => {
    assert.equal((await assertSucceeds(postsOfBAsSeenBy(C))).size, 1);
  });

  it('A no longer reads B\'s comments under a mutual friend\'s post — fewer rows, no error', async () => {
    const seen = await assertSucceeds(getDocs(query(
      collection(as(A), 'posts/c0/comments'), where('audience', 'array-contains', A),
    )));
    assert.equal(seen.size, 0);
    const stillC = await assertSucceeds(getDocs(query(
      collection(as(C), 'posts/c0/comments'), where('audience', 'array-contains', C),
    )));
    assert.equal(stillC.size, 1);
  });

  it('run again, it is allowed and changes nothing', async () => {
    const db = as(B);
    const b = writeBatch(db);
    b.update(doc(db, 'posts/bPost'), { audience: arrayRemove(A) });
    b.update(doc(db, 'posts/c0/comments/bc'), { audience: arrayRemove(A) });
    await assertSucceeds(b.commit());
    assert.deepEqual((await getDoc(doc(db, 'posts/bPost'))).data().audience, [B, C]);
  });

  it('but nobody prunes somebody else\'s post', async () => {
    await assertFails(updateDoc(doc(as(B), 'posts/c0'), { audience: arrayRemove(A) }));
  });
});

describe('the friend list repairs itself, 19 pairs to a write — reconcileFriendMirror', () => {
  /**
   * Audit of build 117. Each missing pair makes the rules read its
   * friendship; 21 in one batch were refused whole, on every launch, so an
   * account with that many to repair never repaired any.
   */
  const friends = Array.from({ length: 45 }, (_, i) => 'uid_m' + String(i).padStart(2, '0'));

  function mirrorBatch(db, others) {
    const b = writeBatch(db);
    for (const f of others) {
      b.set(doc(db, `publicProfiles/${A}/friends/${f}`), { since: serverTimestamp() });
      b.set(doc(db, `publicProfiles/${f}/friends/${A}`), { since: serverTimestamp() });
    }
    return b.commit();
  }

  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      for (const f of friends) {
        await setDoc(doc(db, 'friendships/' + pairId(A, f)), {
          users: [A, f].sort(), requestedBy: A, status: 'accepted',
        });
      }
    });
  });

  it('the old way — 21 pairs in one batch — is refused whole', async () => {
    await assertFails(mirrorBatch(as(A), friends.slice(0, 21)));
  });

  it('19 pairs at a time, all 45 land', async () => {
    const db = as(A);
    for (const chunk of chunksOf(friends, 19)) await assertSucceeds(mirrorBatch(db, chunk));
    const mine = await assertSucceeds(getDocs(collection(db, `publicProfiles/${A}/friends`)));
    assert.equal(mine.size, 45);
  });

  it('a chunk written twice is allowed', async () => {
    await assertSucceeds(mirrorBatch(as(A), friends.slice(0, 19)));
  });

  it('a chunk holding one pair that is no longer friends is refused; the next chunk is not', async () => {
    await seed(async (db) => { await deleteDoc(doc(db, 'friendships/' + pairId(A, friends[0]))); });
    const db = as(A);
    await assertFails(mirrorBatch(db, friends.slice(0, 19)));
    await assertSucceeds(mirrorBatch(db, friends.slice(19, 38)));
  });
});

describe('two people ask each other at once — FriendsRepository.sendRequestTo', () => {
  /**
   * The second request to arrive is an update of the first, which the
   * rules refuse. The app used to read that refusal as a block and say
   * "No one found". It now looks again, with the query below, and says
   * what is there.
   */
  const request = (from, to) => ({
    users: [from, to].sort(), requestedBy: from, status: 'pending',
    profiles: { [from]: { username: 'x', displayName: 'X' }, [to]: { username: 'y' } },
    createdAt: serverTimestamp(),
  });

  before(async () => { await env.clearFirestore(); });

  it('the first lands', async () => {
    await assertSucceeds(setDoc(doc(as(A), 'friendships/' + pairId(A, D)), request(A, D)));
  });

  it('the second, the other way, is refused', async () => {
    await assertFails(setDoc(doc(as(D), 'friendships/' + pairId(A, D)), request(D, A)));
  });

  it('and the look that explains it is allowed, and finds the first', async () => {
    const mine = await assertSucceeds(getDocs(query(
      collection(as(D), 'friendships'), where('users', 'array-contains', D),
    )));
    const found = mine.docs.find((d) => d.data().users.includes(A));
    assert.equal(found.data().status, 'pending');
    assert.equal(found.data().requestedBy, A);
  });

  it('a block, by contrast, leaves nothing to find', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'blocks/' + C + '__' + B), { blocker: C, blocked: B });
    });
    await assertFails(setDoc(doc(as(B), 'friendships/' + pairId(B, C)), request(B, C)));
    const mine = await assertSucceeds(getDocs(query(
      collection(as(B), 'friendships'), where('users', 'array-contains', B),
    )));
    assert.equal(mine.docs.some((d) => d.data().users.includes(C)), false);
  });
});

describe('a share makes the collage record a milestone never had — CollagesRepository.setCover', () => {
  beforeEach(async () => { await env.clearFirestore(); });

  const record = {
    taskId: 'golf', milestoneHours: 20, photoIds: ['golf_1'], edited: false,
    createdAt: Timestamp.fromMillis(1000), coverUrl: 'c', thumbUrl: 't', postId: 'm1',
  };

  it('the owner creates it, merged, with the cover and the post', async () => {
    const db = as(A);
    const ref = doc(db, 'users/' + A + '/collages/golf_20');
    assert.equal((await assertSucceeds(getDoc(ref))).exists(), false);
    await assertSucceeds(setDoc(ref, record, { merge: true }));
    assert.equal((await getDoc(ref)).data().postId, 'm1');
    // And it is in the list "Your work" reads.
    const all = await assertSucceeds(getDocs(query(collection(db, 'users/' + A + '/collages'), orderBy('createdAt', 'desc'))));
    assert.deepEqual(all.docs.map((d) => d.id), ['golf_20']);
  });

  it('nobody else can', async () => {
    for (const db of [as(C), as(D), env.unauthenticatedContext().firestore()]) {
      await assertFails(setDoc(doc(db, 'users/' + A + '/collages/golf_20'), record, { merge: true }));
    }
  });
});

describe('habits: the days from one on, by document id — FirestoreHabitsRepository._readDays', () => {
  beforeEach(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      for (const day of ['2026-12-11', '2026-12-12', '2026-12-13']) {
        await setDoc(doc(db, 'users/' + A + '/habitDays/' + day), { ticks: [{ habitId: 'h', name: 'Read', done: true }] });
      }
    });
  });

  const recent = (db, from) => query(collection(db, 'users/' + A + '/habitDays'), where(documentId(), '>=', from));

  it('the owner gets today alone, or the day just ended with it — never the history', async () => {
    const db = as(A);
    const today = await assertSucceeds(getDocs(recent(db, '2026-12-13')));
    assert.deepEqual(today.docs.map((d) => d.id), ['2026-12-13']);
    const rollover = await assertSucceeds(getDocs(recent(db, '2026-12-12')));
    assert.deepEqual(rollover.docs.map((d) => d.id), ['2026-12-12', '2026-12-13']);
    // A day with no record yet: nothing, not an error.
    const none = await assertSucceeds(getDocs(recent(db, '2026-12-14')));
    assert.equal(none.size, 0);
  });

  it('nobody else can read them', async () => {
    for (const db of [as(C), as(D), env.unauthenticatedContext().firestore()]) {
      await assertFails(getDocs(recent(db, '2026-12-13')));
    }
  });
});

describe('ended friendships — the record a function writes, and the prune it asks for', () => {
  /**
   * Audit before build 122. `endedFriendships/{pairId}` is written by a
   * Cloud Function when an accepted friendship is deleted; the two people
   * may read it and nobody may write it. Each phone then takes the other
   * out of what its owner wrote — with the same arrayRemove the prune has
   * always used, so no write rule had to change.
   */
  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      // A and B were friends; A and C still are.
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), {
        users: [A, C].sort(), requestedBy: A, status: 'accepted',
      });
      await setDoc(doc(db, 'endedFriendships/' + pairId(A, B)), {
        users: [A, B].sort(), endedAt: Timestamp.now(),
      });
      await setDoc(doc(db, 'endedFriendships/' + pairId(C, D)), {
        users: [C, D].sort(), endedAt: Timestamp.now(),
      });
      await setDoc(doc(db, 'posts/aPost'), {
        authorUid: A, type: 'session', audience: [A, B, C], createdAt: 1, commentCount: 0,
      });
      await setDoc(doc(db, 'posts/cPost'), {
        authorUid: C, type: 'session', audience: [C, A, B], createdAt: 2, commentCount: 1,
      });
      await setDoc(doc(db, 'posts/cPost/comments/ac'), { authorUid: A, text: 'a', audience: [C, A, B] });
    });
  });

  const mine = (uid) => getDocs(query(
    collection(as(uid), 'endedFriendships'), where('users', 'array-contains', uid)));

  it('each of the two finds it with the query the app runs — and only their own', async () => {
    const a = await assertSucceeds(mine(A));
    assert.deepEqual(a.docs.map((d) => d.id), [pairId(A, B)]);
    assert.deepEqual(a.docs[0].data().users, [A, B].sort());
    const b = await assertSucceeds(mine(B));
    assert.deepEqual(b.docs.map((d) => d.id), [pairId(A, B)]);
  });

  it('somebody with none gets an empty list, not an error', async () => {
    const e = await assertSucceeds(mine(E_UID));
    assert.equal(e.size, 0);
  });

  it('nobody else reads a pair\'s record, by id or by asking for another person\'s', async () => {
    await assertFails(getDoc(doc(as(C), 'endedFriendships/' + pairId(A, B))));
    await assertFails(getDocs(query(
      collection(as(C), 'endedFriendships'), where('users', 'array-contains', A))));
    await assertFails(getDocs(collection(as(A), 'endedFriendships')));
    await assertFails(getDoc(doc(env.unauthenticatedContext().firestore(), 'endedFriendships/' + pairId(A, B))));
  });

  it('no client writes one: not its own, not a forged one, not an edit, not a delete', async () => {
    const forged = { users: [A, C].sort(), endedAt: serverTimestamp() };
    await assertFails(setDoc(doc(as(A), 'endedFriendships/' + pairId(A, C)), forged));
    await assertFails(updateDoc(doc(as(A), 'endedFriendships/' + pairId(A, B)), { endedAt: serverTimestamp() }));
    await assertFails(deleteDoc(doc(as(A), 'endedFriendships/' + pairId(A, B))));
    await assertFails(deleteDoc(doc(as(B), 'endedFriendships/' + pairId(A, B))));
  });

  it('what the phone then does: takes them out of its own post and its own comment, and they get a shorter feed', async () => {
    const db = as(A);
    const batch = writeBatch(db);
    batch.update(doc(db, 'posts/aPost'), { audience: arrayRemove(B) });
    batch.update(doc(db, 'posts/cPost/comments/ac'), { audience: arrayRemove(B) });
    await assertSucceeds(batch.commit());

    const feed = await assertSucceeds(getDocs(query(
      collection(as(B), 'posts'), where('audience', 'array-contains', B))));
    assert.deepEqual(feed.docs.map((d) => d.id), ['cPost'], 'a shorter feed, not an error');
    // Idempotent: the same again is accepted and changes nothing.
    await assertSucceeds(updateDoc(doc(as(A), 'posts/aPost'), { audience: arrayRemove(B) }));
  });
});

describe('a task finished — the post, its notice, and the records behind it (build 123)', () => {
  const finishedPost = (extra = {}) => ({
    authorUid: A, author: { username: 'tom', displayName: 'Tom' }, type: 'finished',
    createdAt: serverTimestamp(), caption: null, photos: [], audience: [A, C],
    likeCount: 0, commentCount: 0, taskName: 'The Hobbit',
    totalSeconds: 27780, sessionSeconds: 27780, days: 12, sessionCount: 9, photoCount: 14,
    ...extra,
  });
  const notice = (extra = {}) => ({
    type: 'finished', actorUid: A, actorHandle: 'tom', postId: 'f1', taskName: 'The Hobbit',
    at: serverTimestamp(), ...extra,
  });

  before(async () => {
    await env.clearFirestore();
    await seed(async (db) => {
      await setDoc(doc(db, 'friendships/' + pairId(A, C)), {
        users: [A, C].sort(), status: 'accepted', requestedBy: C,
      });
      // What the server writes when a finished post lands.
      await setDoc(doc(db, 'posts/seeded'), { ...finishedPost(), createdAt: Timestamp.now() });
      await setDoc(doc(db, 'notifications/' + C + '/items/seeded'), {
        ...notice({ postId: 'seeded' }), at: Timestamp.now(),
      });
    });
  });

  it('the author posts it, alone, as the app does; it reaches who it names and nobody else', async () => {
    await assertSucceeds(setDoc(doc(as(A), 'posts/f1'), finishedPost()));
    await assertSucceeds(getDoc(doc(as(C), 'posts/f1')));
    await assertFails(getDoc(doc(as(D), 'posts/f1')));
    const feed = await assertSucceeds(getDocs(query(
      collection(as(C), 'posts'), where('audience', 'array-contains', C), orderBy('createdAt', 'desc'))));
    assert.ok(feed.docs.some((d) => d.id === 'f1' && d.data().type === 'finished'));
  });

  it('nobody posts one as somebody else, or to people without themselves in it', async () => {
    await assertFails(setDoc(doc(as(C), 'posts/f2'), finishedPost()));
    await assertFails(setDoc(doc(as(A), 'posts/f3'), finishedPost({ audience: [C] })));
  });

  it('once posted it stays what it is: not the type, the task or its numbers', async () => {
    await assertFails(updateDoc(doc(as(A), 'posts/f1'), { type: 'milestone' }));
    await assertFails(updateDoc(doc(as(A), 'posts/f1'), { totalSeconds: 999999 }));
    await assertFails(updateDoc(doc(as(A), 'posts/f1'), { taskName: 'War and Peace' }));
    await assertSucceeds(updateDoc(doc(as(A), 'posts/f1'), { caption: 'Done.' }));
  });

  it('a friend likes and comments on it as on any post', async () => {
    const db = as(C);
    const b = writeBatch(db);
    b.set(doc(db, 'posts/f1/comments/c1'), {
      authorUid: C, text: 'Well done', audience: [A, C], createdAt: serverTimestamp(),
    });
    b.update(doc(db, 'posts/f1'), { commentCount: increment(1) });
    await assertSucceeds(b.commit());
  });

  it('no app writes its notice: not alone, not beside the post, not with hours, not as a milestone', async () => {
    await assertFails(setDoc(doc(as(A), 'notifications/' + C + '/items/f1'), notice()));
    const db = as(A);
    const b = writeBatch(db);
    b.set(doc(db, 'posts/f9'), finishedPost());
    b.set(doc(db, 'notifications/' + C + '/items/f9'), notice({ postId: 'f9' }));
    await assertFails(b.commit());
    await assertFails(setDoc(doc(as(A), 'notifications/' + C + '/items/f1'), notice({ hours: 7 })));
    // A finished post is not a milestone post: the milestone notice that
    // 107 writes beside a milestone cannot ride on it.
    const b2 = writeBatch(db);
    b2.set(doc(db, 'posts/f10'), finishedPost());
    b2.set(doc(db, 'notifications/' + C + '/items/f10'), {
      type: 'milestone', actorUid: A, actorHandle: 'tom', postId: 'f10', taskName: 'The Hobbit',
      hours: 7, at: serverTimestamp(),
    });
    await assertFails(b2.commit());
  });

  it('the notice the server wrote: its recipient reads it and clears it, its actor may take it back, nobody edits it', async () => {
    const mine = await assertSucceeds(getDocs(query(
      collection(as(C), 'notifications/' + C + '/items'), orderBy('at', 'desc'), limit(50))));
    assert.ok(mine.docs.some((d) => d.id === 'seeded' && d.data().type === 'finished'));
    await assertFails(updateDoc(doc(as(C), 'notifications/' + C + '/items/seeded'), { taskName: 'x' }));
    await assertFails(getDoc(doc(as(D), 'notifications/' + C + '/items/seeded')));
    await assertSucceeds(getDocs(query(collectionGroup(as(A), 'items'), where('actorUid', '==', A))));
    await assertSucceeds(deleteDoc(doc(as(C), 'notifications/' + C + '/items/seeded')));
  });

  it('the author deletes the post', async () => {
    await assertSucceeds(deleteDoc(doc(as(A), 'posts/seeded')));
  });

  it('finishing, and picking up again: the task\'s own field, its owner\'s alone', async () => {
    await seed(async (db) => {
      // A task as every build so far has written it: no finishedAt.
      await setDoc(doc(db, 'users/' + A + '/tasks/t1'), {
        name: 'The Hobbit', secondsByDay: { '2026-12-01': 3600 }, archived: false,
        creditedSessions: [], createdAt: 1,
      });
    });
    await assertSucceeds(updateDoc(doc(as(A), 'users/' + A + '/tasks/t1'), { finishedAt: 1798000000000 }));
    const t = await getDoc(doc(as(A), 'users/' + A + '/tasks/t1'));
    assert.deepEqual(t.data().secondsByDay, { '2026-12-01': 3600 }, 'not a second moved');
    await assertSucceeds(updateDoc(doc(as(A), 'users/' + A + '/tasks/t1'), { finishedAt: deleteField() }));
    await assertFails(updateDoc(doc(as(C), 'users/' + A + '/tasks/t1'), { finishedAt: 1 }));
    await assertFails(getDoc(doc(as(C), 'users/' + A + '/tasks/t1')));
  });

  it('the finished moment is kept with the milestone collages, and is as private', async () => {
    const ref = 'users/' + A + '/collages/t1_0';
    await assertSucceeds(setDoc(doc(as(A), ref), {
      taskId: 't1', milestoneHours: 0, kind: 'finished', taskName: 'The Hobbit', photoIds: ['t1_1'],
      edited: false, totalSeconds: 27780, days: 12, sessions: 9, createdAt: Timestamp.now(),
    }, { merge: true }));
    await assertSucceeds(updateDoc(doc(as(A), ref), { postId: 'f1', coverUrl: 'u', thumbUrl: 'u' }));
    const all = await assertSucceeds(getDocs(query(
      collection(as(A), 'users/' + A + '/collages'), orderBy('createdAt', 'desc'))));
    assert.deepEqual(all.docs.map((d) => d.id), ['t1_0']);
    await assertFails(getDoc(doc(as(C), ref)));
    await assertSucceeds(deleteDoc(doc(as(A), ref)));
  });
});
