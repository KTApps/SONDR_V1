import type { Firestore } from "firebase-admin/firestore";

/**
 * One notice → at most one push, to its own recipient's phones only.
 *
 * Every in-app notice is a document at notifications/{recipient}/items/{id},
 * written by the person who caused it, in the same write as what they did,
 * and checked by the rules (a like only from a friend, and so on). This
 * reads that notice and nothing it was not given: it never decides who
 * hears — the notice's path does.
 */

/** The six kinds that push. A like is in-app only. */
export const PUSHED = ["request", "accepted", "invite", "comment", "reply", "milestone"] as const;
export type PushedType = (typeof PUSHED)[number];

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

/** The name as the app's notices show it: the handle, without "@". */
export function nameOf(notice: Notice): string {
  const h = (notice.actorHandle ?? "").trim();
  return h.startsWith("@") ? h.slice(1) : h;
}

/** The words. Full text: iOS truncates. Never "session". */
export function bodyOf(type: PushedType, notice: Notice, text?: string): string {
  const name = nameOf(notice);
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
      return `${name} reached ${notice.hours ?? 0} hours on ${notice.taskName ?? ""}`;
  }
}

/** Why a notice did or did not push — for the log, and the tests. */
export type Outcome =
  | "sent"
  | "skip:type"
  | "skip:off"
  | "skip:gone"
  | "skip:duplicate"
  | "skip:no-devices";

/**
 * Handle one new notice. Idempotent by notice: a receipt is created before
 * anything is sent, and a second delivery of the same event finds it and
 * stops — a retry never sends twice (it may, at worst, send none).
 */
export async function handleNotice(
  db: Firestore,
  sender: PushSender,
  recipientUid: string,
  noticeId: string,
  notice: Notice,
): Promise<Outcome> {
  const type = notice.type as PushedType;
  if (!PUSHED.includes(type)) return "skip:type";

  const settings = await db.doc(`users/${recipientUid}/meta/settings`).get();
  if (settings.get("pushEnabled") === false) return "skip:off";

  // Just before sending: what it is about must still be there.
  let text: string | undefined;
  if (type === "comment" || type === "reply") {
    if (!notice.postId || !notice.commentId) return "skip:gone";
    const comment = await db.doc(`posts/${notice.postId}/comments/${notice.commentId}`).get();
    if (!comment.exists) return "skip:gone";
    text = String(comment.get("text") ?? "");
  } else if (type === "milestone") {
    if (!notice.postId) return "skip:gone";
    const post = await db.doc(`posts/${notice.postId}`).get();
    if (!post.exists) return "skip:gone";
  }

  const devices = await db.collection(`users/${recipientUid}/devices`).get();
  if (devices.empty) return "skip:no-devices";

  try {
    await db.doc(`pushReceipts/${recipientUid}_${noticeId}`).create({ at: new Date() });
  } catch {
    return "skip:duplicate";
  }

  const tokens = devices.docs.map((d) => d.id);
  const data: Record<string, string> = { type };
  if (notice.postId) data.postId = notice.postId;
  if (notice.commentId) data.commentId = notice.commentId;
  if (notice.actorUid) data.fromUid = notice.actorUid;
  const results = await sender.send(recipientUid, tokens, {
    title: "sondr",
    body: bodyOf(type, notice, text),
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
