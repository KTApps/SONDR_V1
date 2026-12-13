import { Timestamp, type Firestore } from "firebase-admin/firestore";

/**
 * One notice → at most one push, to its own recipient's phones only.
 *
 * Every in-app notice is a document at notifications/{recipient}/items/{id},
 * written by the person who caused it, in the same write as what they did,
 * and checked by the rules (a like only from a friend, and so on) — or, for
 * a milestone from build 116 on, by the server (see milestone.ts). This
 * reads that notice and nothing it was not given: it never decides who
 * hears — the notice's path does.
 */

/** The six kinds that push. A like is in-app only. */
export const PUSHED = ["request", "accepted", "invite", "comment", "reply", "milestone"] as const;
export type PushedType = (typeof PUSHED)[number];

/**
 * A notice as stored. Only its type, its ids and actorUid are used: the
 * rules tie actorUid to the writer, and the ids are checked against what
 * they name. actorHandle, taskName and hours are the sender's own words
 * and never reach a push (see [Facts]).
 */
export interface Notice {
  type?: string;
  actorUid?: string;
  actorHandle?: string;
  postId?: string;
  commentId?: string;
  taskName?: string;
  hours?: number;
}

export interface PushMessage {
  title: string;
  body: string;
  /** What the tap needs, and nothing else. */
  data: Record<string, string>;
  /** iOS threads a post's pushes together. */
  threadId?: string;
}

export interface SendResult {
  ok: boolean;
  /** The token is dead: APNs/FCM said so. */
  invalid: boolean;
}

export interface PushSender {
  send(recipientUid: string, tokens: string[], message: PushMessage): Promise<SendResult[]>;
}

/**
 * What a push says, every word of it read by the function itself — never
 * a name, a text or a figure off the notice, which its sender wrote:
 *
 *  - the name, from the sender's public profile, found by the notice's
 *    actorUid (the rules insist it is the writer's own uid);
 *  - a comment's or reply's text, from the comment;
 *  - a milestone's hours and task, from the post.
 */
export interface Facts {
  name: string;
  text?: string;
  hours?: number;
  taskName?: string;
}

/** A handle as the app shows it: without "@". */
export function bare(handle: string): string {
  const h = handle.trim();
  return h.startsWith("@") ? h.slice(1) : h;
}

/** The words. Full text: iOS truncates. Never "session". */
export function bodyOf(type: PushedType, facts: Facts): string {
  const { name, text } = facts;
  switch (type) {
    case "request":
      return `${name} sent you a friend request`;
    case "accepted":
      return `${name} accepted your friend request`;
    case "invite":
      return `${name} joined sondr from your link`;
    case "comment":
      return `${name} commented: ${text ?? ""}`;
    case "reply":
      return `${name} replied: ${text ?? ""}`;
    case "milestone":
      return `${name} reached ${facts.hours ?? 0} hours on ${facts.taskName ?? ""}`;
  }
}

/** Why a notice did or did not push — for the log, and the tests. */
export type Outcome =
  | "sent"
  | "skip:type"
  | "skip:off"
  | "skip:gone"
  | "skip:unverified"
  | "skip:duplicate"
  | "skip:limit"
  | "skip:no-devices";

/**
 * The push ledger: `_pushLedger`, server-only (no client rule matches it),
 * every record carrying `expiresAt` for the TTL policy in
 * firestore.indexes.json to delete it after eight days.
 *
 *  - `ev_{recipient}_{type}_{event}`: this recipient has been pushed this
 *    event — a second notice for it sends nothing.
 *  - `pair_{pairId}`: when a friend-request push last went between these two.
 *  - `rate_{sender}`: when this sender's friend-request pushes went, the
 *    last 24 hours of them.
 */
export const LEDGER = "_pushLedger";
const DAY_MS = 24 * 60 * 60 * 1000;
export const LEDGER_TTL_MS = 8 * DAY_MS;
/** Friend-request pushes one sender may cause in any 24 hours. */
export const REQUESTS_PER_DAY = 20;
/** One friend-request push per pair per this long; a re-request in it stays in-app. */
export const PAIR_WINDOW_MS = 7 * DAY_MS;

/** The two uids sorted and joined — Friendship.pairId's shape. */
export function pairOf(a: string, b: string): string {
  return a < b ? `${a}__${b}` : `${b}__${a}`;
}

/**
 * Which event a notice announces, for "one push per event". A request is
 * not here: each request is a new event, and is held to the pair and
 * sender limits instead.
 */
export function eventOf(type: PushedType, recipientUid: string, notice: Notice): string | null {
  const actor = notice.actorUid ?? "";
  switch (type) {
    case "accepted":
    case "invite":
      return pairOf(actor, recipientUid);
    case "comment":
    case "reply":
      return notice.postId && notice.commentId ? `${notice.postId}_${notice.commentId}` : null;
    case "milestone":
      return notice.postId ?? null;
    case "request":
      return null;
  }
}

/**
 * Claim the right to push this notice, or say why not — in one
 * transaction, so two deliveries of one event cannot both claim it.
 */
export async function claim(
  db: Firestore,
  type: PushedType,
  recipientUid: string,
  notice: Notice,
  now: Date,
): Promise<"ok" | "skip:duplicate" | "skip:limit"> {
  const expiresAt = Timestamp.fromMillis(now.getTime() + LEDGER_TTL_MS);
  const at = Timestamp.fromDate(now);
  const actor = notice.actorUid ?? "";
  if (type !== "request") {
    const event = eventOf(type, recipientUid, notice);
    if (!event) return "skip:duplicate";
    const ref = db.doc(`${LEDGER}/ev_${recipientUid}_${type}_${event}`);
    return db.runTransaction(async (tx) => {
      if ((await tx.get(ref)).exists) return "skip:duplicate" as const;
      tx.create(ref, { at, expiresAt });
      return "ok" as const;
    });
  }
  const pairRef = db.doc(`${LEDGER}/pair_${pairOf(actor, recipientUid)}`);
  const rateRef = db.doc(`${LEDGER}/rate_${actor}`);
  return db.runTransaction(async (tx) => {
    const [pair, rate] = await Promise.all([tx.get(pairRef), tx.get(rateRef)]);
    const last = pair.get("at") as Timestamp | undefined;
    if (last && now.getTime() - last.toMillis() < PAIR_WINDOW_MS) return "skip:limit" as const;
    const recent = ((rate.get("sent") as Timestamp[] | undefined) ?? []).filter(
      (t) => now.getTime() - t.toMillis() < DAY_MS,
    );
    if (recent.length >= REQUESTS_PER_DAY) return "skip:limit" as const;
    tx.set(pairRef, { at, expiresAt });
    tx.set(rateRef, { sent: [...recent, at], expiresAt });
    return "ok" as const;
  });
}

function reaches(audience: unknown, uid: string): boolean {
  return Array.isArray(audience) && audience.includes(uid);
}

/**
 * Handle one new notice. At most one push per event: the ledger is
 * claimed before anything is sent, so a retry, or a second notice for the
 * same event, finds the claim and stops — it never sends twice (it may, at
 * worst, send none). Friend requests are held to the pair and sender
 * limits too. A notice over a limit still stands in the app; only the push
 * is skipped.
 */
export async function handleNotice(
  db: Firestore,
  sender: PushSender,
  recipientUid: string,
  _noticeId: string,
  notice: Notice,
  now: Date = new Date(),
): Promise<Outcome> {
  const type = notice.type as PushedType;
  if (!PUSHED.includes(type)) return "skip:type";

  const settings = await db.doc(`users/${recipientUid}/meta/settings`).get();
  if (settings.get("pushEnabled") === false) return "skip:off";

  // Who sent it, by the uid the rules tied to the writer.
  const actor = notice.actorUid;
  if (!actor) return "skip:unverified";
  const profile = await db.doc(`publicProfiles/${actor}`).get();
  const name = bare(String(profile.get("handle") ?? "")) || String(profile.get("displayName") ?? "").trim();
  if (!name) return "skip:unverified";
  const facts: Facts = { name };

  // Just before sending: what it is about must still be there — and be
  // what the notice says it is: the sender's own comment or post, on a
  // post that reaches the recipient.
  if (type === "comment" || type === "reply") {
    if (!notice.postId || !notice.commentId) return "skip:gone";
    const [post, comment] = await Promise.all([
      db.doc(`posts/${notice.postId}`).get(),
      db.doc(`posts/${notice.postId}/comments/${notice.commentId}`).get(),
    ]);
    if (!post.exists || !comment.exists) return "skip:gone";
    if (comment.get("authorUid") !== actor) return "skip:unverified";
    if (!reaches(post.get("audience"), recipientUid)) return "skip:unverified";
    facts.text = String(comment.get("text") ?? "");
  } else if (type === "milestone") {
    if (!notice.postId) return "skip:gone";
    const post = await db.doc(`posts/${notice.postId}`).get();
    if (!post.exists) return "skip:gone";
    if (post.get("authorUid") !== actor || post.get("type") !== "milestone") return "skip:unverified";
    if (!reaches(post.get("audience"), recipientUid)) return "skip:unverified";
    facts.hours = Number(post.get("milestoneHours") ?? 0);
    facts.taskName = String(post.get("taskName") ?? "");
  }

  const devices = await db.collection(`users/${recipientUid}/devices`).get();
  if (devices.empty) return "skip:no-devices";

  const claimed = await claim(db, type, recipientUid, notice, now);
  if (claimed !== "ok") return claimed;

  const tokens = devices.docs.map((d) => d.id);
  const data: Record<string, string> = { type };
  if (notice.postId) data.postId = notice.postId;
  if (notice.commentId) data.commentId = notice.commentId;
  if (notice.actorUid) data.fromUid = notice.actorUid;
  const results = await sender.send(recipientUid, tokens, {
    title: "sondr",
    body: bodyOf(type, facts),
    data,
    threadId: notice.postId,
  });

  // Dead tokens go, so a phone that is gone stops being sent to.
  await Promise.all(
    results.map((r, i) =>
      r.invalid ? db.doc(`users/${recipientUid}/devices/${tokens[i]}`).delete() : Promise.resolve(),
    ),
  );
  return "sent";
}
