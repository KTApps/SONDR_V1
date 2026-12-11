import { strict as assert } from 'node:assert';
import { beforeEach, after, describe, it } from 'node:test';
import { createRequire } from 'node:module';

/**
 * Build 116's server side, in the emulators: one push per event, the
 * friend-request limits, the milestone notices the server now writes, and
 * the report alert. Run with the push tests:
 *
 *   npx -y firebase-tools@13.35.1 emulators:exec --only firestore,functions \
 *     --project demo-sondr "npm --prefix functions test"
 *
 * ADMIN_UIDS for the demo project is set in functions/.env.demo-sondr.
 */
const require = createRequire(import.meta.url);
const { initializeApp } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { handleNotice, REQUESTS_PER_DAY } = require('../lib/push.js');
const { fanOutMilestone } = require('../lib/milestone.js');
const { handleReport, adminsOf, reportBody } = require('../lib/report.js');

const app = initializeApp({ projectId: 'demo-sondr' }, 'safety');
const db = getFirestore(app);

const A = 'uid_author';
const C = 'uid_friend';
const E = 'uid_other';
const ADMIN = 'uid_admin';
const pair = (a, b) => [a, b].sort().join('__');
const DAY = 24 * 60 * 60 * 1000;

async function clear() {
  await fetch(`http://${process.env.FIRESTORE_EMULATOR_HOST}/emulator/v1/projects/demo-sondr/databases/(default)/documents`, { method: 'DELETE' });
}

async function waitFor(path) {
  const ref = db.doc(path);
  for (let i = 0; i < 150; i++) {
    const snap = await ref.get();
    if (snap.exists) return snap.data();
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`nothing at ${path}`);
}

async function outbox() {
  return (await db.collection('_pushOutbox').get()).docs.map((d) => d.data());
}

/** A sender that records instead of sending, for the direct calls. */
function recorder() {
  const sent = [];
  return {
    sent,
    async send(uid, tokens, m) {
      sent.push(...tokens.map((t) => ({ uid, token: t, body: m.body })));
      return tokens.map(() => ({ ok: true, invalid: false }));
    },
  };
}

async function device(uid, token) {
  await db.doc(`users/${uid}/devices/${token}`).set({ platform: 'ios' });
}

async function friends(a, b) {
  await db.doc(`friendships/${pair(a, b)}`).set({ users: [a, b].sort(), status: 'accepted', requestedBy: a });
}

describe('one push per event', () => {
  beforeEach(async () => {
    await clear();
    await device(A, 'tok-a');
    await db.doc(`publicProfiles/${C}`).set({ handle: 'cass' });
    await db.doc('posts/p').set({ authorUid: A, audience: [A, C], type: 'session' });
    await db.doc('posts/p/comments/c1').set({ authorUid: C, text: 'Nice', audience: [A, C] });
  });
  after(clear);

  it('two notices for the same comment: one push', async () => {
    const notice = { type: 'comment', actorUid: C, actorHandle: 'cass', postId: 'p', commentId: 'c1', at: new Date() };
    await db.doc(`notifications/${A}/items/one`).set(notice);
    assert.equal((await waitFor(`_pushOutcomes/${A}_one`)).outcome, 'sent');
    await db.doc(`notifications/${A}/items/two`).set(notice);
    assert.equal((await waitFor(`_pushOutcomes/${A}_two`)).outcome, 'skip:duplicate');
    assert.equal((await outbox()).length, 1);
    // The second notice still stands in the app; only the push was skipped.
    assert.ok((await db.doc(`notifications/${A}/items/two`).get()).exists);
  });

  it('an acceptance announced twice: one push', async () => {
    const r = recorder();
    const n = { type: 'accepted', actorUid: C };
    assert.equal(await handleNotice(db, r, A, 'x1', n), 'sent');
    assert.equal(await handleNotice(db, r, A, 'x2', n), 'skip:duplicate');
    assert.equal(r.sent.length, 1);
  });
});

describe('friend-request pushes: 20 per sender a day, 1 per pair a week', () => {
  const people = Array.from({ length: REQUESTS_PER_DAY + 1 }, (_, i) => 'uid_r' + String(i).padStart(2, '0'));
  beforeEach(async () => {
    await clear();
    await db.doc(`publicProfiles/${C}`).set({ handle: 'cass' });
    for (const p of [...people, A]) await device(p, 'tok-' + p);
  });
  after(clear);

  it(`the ${REQUESTS_PER_DAY + 1}st in 24 hours sends nothing; a day on, one goes again`, async () => {
    const r = recorder();
    const t0 = new Date('2026-12-11T09:00:00Z');
    for (let i = 0; i < REQUESTS_PER_DAY; i++) {
      const at = new Date(t0.getTime() + i * 60_000);
      assert.equal(await handleNotice(db, r, people[i], 'q' + i, { type: 'request', actorUid: C }, at), 'sent', `request ${i + 1}`);
    }
    const last = people[REQUESTS_PER_DAY];
    assert.equal(await handleNotice(db, r, last, 'q-over', { type: 'request', actorUid: C }, new Date(t0.getTime() + 3 * 3600_000)), 'skip:limit');
    assert.equal(r.sent.length, REQUESTS_PER_DAY);
    // Rolling: a day after the first, the first has aged out.
    assert.equal(await handleNotice(db, r, last, 'q-later', { type: 'request', actorUid: C }, new Date(t0.getTime() + DAY + 60_000)), 'sent');
  });

  it('a second request push to the same person within 7 days: none; after 7 days: sent', async () => {
    const r = recorder();
    const t0 = new Date('2026-12-11T09:00:00Z');
    assert.equal(await handleNotice(db, r, A, 'r1', { type: 'request', actorUid: C }, t0), 'sent');
    // Declined, asked again the next day: the notice stands, no push.
    assert.equal(await handleNotice(db, r, A, 'r2', { type: 'request', actorUid: C }, new Date(t0.getTime() + DAY)), 'skip:limit');
    assert.equal(await handleNotice(db, r, A, 'r3', { type: 'request', actorUid: C }, new Date(t0.getTime() + 7 * DAY - 60_000)), 'skip:limit');
    assert.equal(await handleNotice(db, r, A, 'r4', { type: 'request', actorUid: C }, new Date(t0.getTime() + 7 * DAY + 60_000)), 'sent');
    assert.equal(r.sent.length, 2);
  });

  it('every record carries an expiry eight days on, for the TTL to clear', async () => {
    const r = recorder();
    const t0 = new Date('2026-12-11T09:00:00Z');
    await handleNotice(db, r, A, 'r1', { type: 'request', actorUid: C }, t0);
    const docs = (await db.collection('_pushLedger').get()).docs;
    assert.ok(docs.length >= 2);
    for (const d of docs) assert.equal(d.get('expiresAt').toMillis(), t0.getTime() + 8 * DAY);
  });
});

describe('milestone notices, written by the server', () => {
  const post = (audience, extra = {}) => ({
    authorUid: A, author: { username: 'ann' }, type: 'milestone', audience,
    taskName: 'Golf', milestoneHours: 20, ...extra,
  });
  beforeEach(clear);
  after(clear);

  it('one for every friend in the audience, none for the author, none for a stranger', async () => {
    await friends(A, C);
    await friends(A, E);
    await db.doc('posts/m').set(post([A, C, E, 'uid_stranger']));
    await waitFor('_pushOutcomes/fanout_m');
    for (const u of [C, E]) {
      const n = await db.doc(`notifications/${u}/items/m`).get();
      assert.ok(n.exists, u);
      assert.deepEqual(
        { type: n.get('type'), actorUid: n.get('actorUid'), actorHandle: n.get('actorHandle'), postId: n.get('postId'), taskName: n.get('taskName'), hours: n.get('hours') },
        { type: 'milestone', actorUid: A, actorHandle: 'ann', postId: 'm', taskName: 'Golf', hours: 20 },
      );
    }
    assert.equal((await db.collection(`notifications/${A}/items`).get()).size, 0);
    assert.equal((await db.collection('notifications/uid_stranger/items').get()).size, 0);
  });

  it('a friend with a phone is pushed once, and a second run writes nothing', async () => {
    await friends(A, C);
    await device(C, 'tok-c');
    await db.doc(`publicProfiles/${A}`).set({ handle: 'ann' });
    await db.doc('posts/m').set(post([A, C]));
    assert.equal((await waitFor(`_pushOutcomes/${C}_m`)).outcome, 'sent');
    assert.equal(await fanOutMilestone(db, 'm'), 0);
    const sent = await outbox();
    assert.deepEqual(sent.map((s) => [s.recipientUid, s.body]), [[C, 'ann reached 20 hours on Golf']]);
  });

  it('a 107 post, which wrote its own notices: none doubled', async () => {
    await friends(A, C);
    await friends(A, E);
    // 107's batch: the post and C's notice together. E's is missing (say,
    // a friend added since), so the server writes only that one.
    await db.doc(`notifications/${C}/items/m107`).set({ type: 'milestone', actorUid: A, actorHandle: 'ann-107', postId: 'm107', taskName: 'Golf', hours: 20, at: new Date() });
    await db.doc('posts/m107').set(post([A, C]));
    await waitFor('_pushOutcomes/fanout_m107');
    assert.equal((await db.doc(`notifications/${C}/items/m107`).get()).get('actorHandle'), 'ann-107');
    assert.equal((await db.collection(`notifications/${C}/items`).get()).size, 1);
    await db.doc('posts/m107').update({ audience: [A, C, E] });
    assert.equal(await fanOutMilestone(db, 'm107'), 1);
    assert.equal((await db.collection(`notifications/${C}/items`).get()).size, 1);
  });

  it('a post deleted before the fan-out: no notices', async () => {
    await friends(A, C);
    await db.doc('posts/gone').set(post([A, C]));
    await waitFor('_pushOutcomes/fanout_gone');
    await clear();
    await friends(A, C);
    // Called directly: the post is not there when it runs.
    assert.equal(await fanOutMilestone(db, 'gone'), 0);
    assert.equal((await db.collection(`notifications/${C}/items`).get()).size, 0);
  });

  it('a session post: no notices', async () => {
    await friends(A, C);
    await db.doc('posts/s').set(post([A, C], { type: 'session' }));
    assert.equal(await fanOutMilestone(db, 's'), 0);
    assert.equal((await db.collection(`notifications/${C}/items`).get()).size, 0);
  });

  it('200 friends: every one receives exactly one', async () => {
    const many = Array.from({ length: 200 }, (_, i) => 'uid_f' + String(i).padStart(3, '0'));
    const w = db.bulkWriter();
    for (const f of many) w.set(db.doc(`friendships/${pair(A, f)}`), { users: [A, f].sort(), status: 'accepted', requestedBy: A });
    await w.close();
    await db.doc('posts/big').set(post([A, ...many]));
    assert.equal((await waitFor('_pushOutcomes/fanout_big')).outcome, 200);
    const snap = await db.collectionGroup('items').where('postId', '==', 'big').get();
    assert.equal(snap.size, 200);
    assert.deepEqual([...new Set(snap.docs.map((d) => d.ref.parent.parent.id))].sort(), many);
  });
});

describe('the report alert', () => {
  beforeEach(async () => {
    await clear();
    await device(ADMIN, 'tok-admin');
    await device(C, 'tok-reporter');
    await device(A, 'tok-reported');
  });
  after(clear);

  it('the admin\'s phone hears "New report: post · spam"; nobody else\'s does', async () => {
    await db.doc('reports/rep1').set({ reporterUid: C, targetType: 'post', targetKey: 'p', targetOwnerUid: A, reason: 'spam', createdAt: new Date() });
    assert.equal((await waitFor('_pushOutcomes/report_rep1')).outcome, 'sent');
    const sent = await outbox();
    assert.deepEqual(sent.map((s) => [s.recipientUid, s.token, s.body]), [[ADMIN, 'tok-admin', 'New report: post · spam']]);
    assert.deepEqual(sent[0].data, { type: 'report' });
  });

  it('a person is called a person', () => {
    assert.equal(reportBody({ targetType: 'user', reason: 'hate' }), 'New report: person · hate');
    assert.equal(reportBody({ targetType: 'comment', reason: 'other' }), 'New report: comment · other');
  });

  it('ADMIN_UIDS missing or empty: no push and no error', async () => {
    assert.deepEqual(adminsOf(undefined), []);
    assert.deepEqual(adminsOf(''), []);
    assert.deepEqual(adminsOf(' a, b ,,a'), ['a', 'b']);
    const r = recorder();
    assert.equal(await handleReport(db, r, 'rep2', { targetType: 'post', reason: 'spam' }, []), 'skip:no-admin');
    assert.equal(r.sent.length, 0);
  });

  it('once per report', async () => {
    const r = recorder();
    const rep = { targetType: 'comment', reason: 'sexual' };
    assert.equal(await handleReport(db, r, 'rep3', rep, [ADMIN]), 'sent');
    assert.equal(await handleReport(db, r, 'rep3', rep, [ADMIN]), 'skip:duplicate');
    assert.equal(r.sent.length, 1);
  });
});
