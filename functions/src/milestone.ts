import { FieldValue, type DocumentReference, type Firestore } from "firebase-admin/firestore";

import { pairOf } from "./push";

/**
 * A milestone post's notices, written by the server.
 *
 * Up to build 115 the app wrote a milestone post and one notice per friend
 * in a single batch. Firestore allows that batch 20 document lookups, each
 * notice spends one on its friendship, so a post to 21 or more friends was
 * refused whole — the post never landed. From 116 the app writes the post
 * alone and this writes the notices, with admin rights, in as many batches
 * as it takes.
 *
 * A notice's id is the post's id, as the app has always named it. So a
 * post from 107, which still writes its own, finds them there and nothing
 * is doubled; and a second run of this for the same post writes nothing.
 *
 * Only to the post's audience, never its author, and only to people who
 * are the author's accepted friends now — an audience is the author's to
 * write, and a modified app could fill one with strangers.
 */
export async function fanOutMilestone(db: Firestore, postId: string): Promise<number> {
  const post = await db.doc(`posts/${postId}`).get();
  if (!post.exists || post.get("type") !== "milestone") return 0;
  const author = String(post.get("authorUid") ?? "");
  if (!author) return 0;
  const audience = post.get("audience");
  const others = [...new Set(Array.isArray(audience) ? audience.map(String) : [])].filter(
    (u) => u && u !== author,
  );
  if (others.length === 0) return 0;

  const friends = await accepted(db, author, others);
  const refs = friends.map((u) => db.doc(`notifications/${u}/items/${postId}`));
  const missing = await absent(db, refs);
  if (missing.length === 0) return 0;

  const notice = {
    type: "milestone",
    actorUid: author,
    actorHandle: String((post.get("author") as { username?: unknown } | undefined)?.username ?? ""),
    postId,
    taskName: String(post.get("taskName") ?? ""),
    hours: Math.trunc(Number(post.get("milestoneHours") ?? 0)),
    at: FieldValue.serverTimestamp(),
  };
  let written = 0;
  const writer = db.bulkWriter();
  // Already there — written since we looked — is not a failure: the
  // notice exists, which is all this is for.
  writer.onWriteError((e) => {
    if (e.code !== 6 /* ALREADY_EXISTS */) console.error("milestone notice", e.documentRef.path, e.message);
    return false;
  });
  for (const ref of missing) {
    writer.create(ref, notice).then(() => written++, () => undefined);
  }
  await writer.close();
  return written;
}

/** Those of [others] whose friendship with [author] is accepted. */
async function accepted(db: Firestore, author: string, others: string[]): Promise<string[]> {
  const out: string[] = [];
  for (let i = 0; i < others.length; i += 100) {
    const chunk = others.slice(i, i + 100);
    const snaps = await db.getAll(...chunk.map((u) => db.doc(`friendships/${pairOf(author, u)}`)));
    snaps.forEach((s, j) => {
      if (s.exists && s.get("status") === "accepted") out.push(chunk[j]);
    });
  }
  return out;
}

/** Those of [refs] with no document yet. */
async function absent(db: Firestore, refs: DocumentReference[]): Promise<DocumentReference[]> {
  const out: DocumentReference[] = [];
  for (let i = 0; i < refs.length; i += 100) {
    const chunk = refs.slice(i, i + 100);
    const snaps = await db.getAll(...chunk);
    snaps.forEach((s, j) => {
      if (!s.exists) out.push(chunk[j]);
    });
  }
  return out;
}
