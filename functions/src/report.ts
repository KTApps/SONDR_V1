import { Timestamp, type Firestore } from "firebase-admin/firestore";

import { LEDGER, LEDGER_TTL_MS, type PushSender } from "./push";

/** A report as stored — see the reports rule in firestore.rules. */
export interface Report {
  targetType?: string;
  reason?: string;
}

export type ReportOutcome = "sent" | "skip:no-admin" | "skip:no-devices" | "skip:duplicate";

/** What the admin's phone says: "New report: post · spam". */
export function reportBody(report: Report): string {
  const what = report.targetType === "user" ? "person" : String(report.targetType ?? "something");
  return `New report: ${what} · ${String(report.reason ?? "other")}`;
}

/** ADMIN_UIDS as set: comma-separated uids. Empty or unset is nobody. */
export function adminsOf(param: string | undefined): string[] {
  return [...new Set((param ?? "").split(",").map((u) => u.trim()).filter(Boolean))];
}

/**
 * Tell the admins a report has arrived. To their phones only; nothing
 * about the reporter or the reported in the push, which iOS may show on a
 * Lock Screen — the report itself is read in the console. Once per report.
 */
export async function handleReport(
  db: Firestore,
  sender: PushSender,
  reportId: string,
  report: Report,
  admins: string[],
  now: Date = new Date(),
): Promise<ReportOutcome> {
  if (admins.length === 0) return "skip:no-admin";
  const phones = await Promise.all(
    admins.map(async (uid) => ({
      uid,
      tokens: (await db.collection(`users/${uid}/devices`).get()).docs.map((d) => d.id),
    })),
  );
  if (phones.every((p) => p.tokens.length === 0)) return "skip:no-devices";
  try {
    await db.doc(`${LEDGER}/report_${reportId}`).create({
      at: Timestamp.fromDate(now),
      expiresAt: Timestamp.fromMillis(now.getTime() + LEDGER_TTL_MS),
    });
  } catch {
    return "skip:duplicate";
  }
  const message = { title: "sondr", body: reportBody(report), data: { type: "report" } };
  await Promise.all(
    phones.filter((p) => p.tokens.length > 0).map((p) => sender.send(p.uid, p.tokens, message)),
  );
  return "sent";
}
