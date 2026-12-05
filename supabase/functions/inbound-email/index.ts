// Receives forwarded Teams messages (as email, posted by the inbound email service),
// finds homework deadlines with the AI (or simple rules if no AI key is set),
// and saves them into the matching user's account.
//
// Secrets (Supabase > Edge Functions > Secrets):
//   INBOUND_SECRET     required: must match ?key=... in the webhook URL
//   ANTHROPIC_API_KEY  optional: without it, only the free rules run
//   AI_MODEL           optional: default "claude-sonnet-5-5"

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const INBOUND_SECRET = Deno.env.get("INBOUND_SECRET") ?? "";
const ANTHROPIC_KEY = Deno.env.get("ANTHROPIC_API_KEY") ?? "";
const AI_MODEL = Deno.env.get("AI_MODEL") ?? "claude-sonnet-5-5";

type Item = {
  id: string;
  kind: "due" | "test" | "event";
  title: string;
  subject: string;
  start: string;
  end: string;
  time: string | null;
  unsure: boolean;
  note: string;
  teams: string;
};

const db = (path: string, init: RequestInit = {}) =>
  fetch(`${SUPABASE_URL}/rest/v1/${path}`, {
    ...init,
    headers: {
      apikey: SERVICE_KEY,
      Authorization: `Bearer ${SERVICE_KEY}`,
      "Content-Type": "application/json",
      ...(init.headers ?? {}),
    },
  });

function sgNow(): Date {
  return new Date(Date.now() + 8 * 3600 * 1000); // Singapore time, as a UTC-shifted date
}
const ymd = (d: Date) => d.toISOString().slice(0, 10);

function slug(s: string) {
  return s.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "").slice(0, 50);
}

// ---------- reading the forwarded email ----------
function findCode(payload: any): string | null {
  const candidates: string[] = [];
  const env = payload?.envelope ?? {};
  if (typeof env.to === "string") candidates.push(env.to);
  if (Array.isArray(env.recipients)) candidates.push(...env.recipients);
  const h = payload?.headers ?? {};
  for (const k of ["to", "To", "delivered_to", "Delivered-To", "x_original_to"]) {
    const v = h[k];
    if (typeof v === "string") candidates.push(v);
    if (Array.isArray(v)) candidates.push(...v);
  }
  for (const c of candidates) {
    const m = /\+([a-z0-9]{10})@/i.exec(c);
    if (m) return m[1].toLowerCase();
  }
  return null;
}

function messageText(payload: any): { subject: string; body: string; sentAt: Date } {
  const h = payload?.headers ?? {};
  const subject = String(h.subject ?? h.Subject ?? "").slice(0, 300);
  let body = String(payload?.plain ?? "");
  if (!body && payload?.html) {
    body = String(payload.html).replace(/<br\s*\/?>/gi, "\n").replace(/<\/p>/gi, "\n").replace(/<[^>]+>/g, " ");
  }
  body = body.replace(/&nbsp;/g, " ").replace(/&amp;/g, "&").replace(/[ \t]+/g, " ").trim().slice(0, 8000);
  const posted = /Posted at \(UTC\):\s*([0-9T:\-\.Z]+)/.exec(body)?.[1];
  const dateHeader = h.date ?? h.Date;
  const sentAt = new Date(posted ?? dateHeader ?? Date.now());
  return { subject, body, sentAt: isNaN(sentAt.getTime()) ? new Date() : sentAt };
}

// ---------- free rules ----------
const DEADLINE_WORDS =
  /\b(due|submit|submission|hand ?in|deadline|homework|hw|worksheet|assignment|test|quiz|exam|complete|bring|consent form|by (mon|tue|wed|thu|fri|sat|sun|tomorrow|today|next|this|\d))/i;
const NOISE =
  /\b(meeting (started|ended)|joined the (meeting|team)|has been added to the team|reacted to|recording is ready)\b/i;

function looksRelevant(subject: string, body: string) {
  const text = `${subject}\n${body}`;
  if (NOISE.test(text) && !DEADLINE_WORDS.test(text)) return false;
  if (/"dueDateTime"|"dueDate"|assignment/i.test(text)) return true;
  return DEADLINE_WORDS.test(text);
}

const WEEKDAYS = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"];
const MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];

function rulesDate(text: string, from: Date): { date: string; unsure: boolean } | null {
  const t = text.toLowerCase();
  const base = new Date(from.getTime() + 8 * 3600 * 1000);
  base.setUTCHours(0, 0, 0, 0);
  if (/\btomorrow\b/.test(t)) return { date: ymd(new Date(base.getTime() + 86400000)), unsure: false };
  const dm = /\b(\d{1,2})\s*(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b/.exec(t);
  if (dm) {
    const d = new Date(Date.UTC(base.getUTCFullYear(), MONTHS.indexOf(dm[2]), +dm[1]));
    if (d < base) d.setUTCFullYear(d.getUTCFullYear() + 1);
    return { date: ymd(d), unsure: false };
  }
  const sl = /\b(\d{1,2})\/(\d{1,2})\b/.exec(t);
  if (sl) {
    const d = new Date(Date.UTC(base.getUTCFullYear(), +sl[2] - 1, +sl[1]));
    if (d < base) d.setUTCFullYear(d.getUTCFullYear() + 1);
    return { date: ymd(d), unsure: false };
  }
  const wd = new RegExp(`\\b(next\\s+)?(${WEEKDAYS.join("|")})\\b`).exec(t);
  if (wd) {
    const target = WEEKDAYS.indexOf(wd[2]);
    let add = (target - base.getUTCDay() + 7) % 7;
    if (add === 0) add = 7; // "Friday" said on a Friday means next week
    if (wd[1]) add += 7; // "next Friday": the one after (a guess, so it's marked unsure)
    return { date: ymd(new Date(base.getTime() + add * 86400000)), unsure: true };
  }
  return null;
}

function rulesExtract(subject: string, body: string, sentAt: Date, channel: string): Item[] {
  const found = rulesDate(body, sentAt);
  if (!found) return [];
  const firstLine = body.split("\n").map((l) => l.trim()).find((l) => l && !/^from:/i.test(l)) ?? subject;
  const title = firstLine.replace(/\s+/g, " ").slice(0, 60);
  const kind: Item["kind"] = /\b(test|quiz|exam)\b/i.test(body) ? "test" : "due";
  return [{
    id: `teams-${slug(`${channel}-${title}-${found.date}`)}`,
    kind,
    title,
    subject: "",
    start: found.date,
    end: found.date,
    time: null,
    unsure: true, // rules are rough, so always ask the user to check
    note: `Found by simple rules (no AI). ${channel ? `From ${channel}. ` : ""}Check the date in Teams.`,
    teams: "",
  }];
}

// ---------- AI ----------
async function aiExtract(
  subject: string,
  body: string,
  sentAt: Date,
  existing: { id: string; title: string; start: string; subject: string }[],
): Promise<Item[] | null> {
  if (!ANTHROPIC_KEY) return null;
  const sentSg = new Date(sentAt.getTime() + 8 * 3600 * 1000).toISOString().slice(0, 16).replace("T", " ");
  const system = `You read one Teams message forwarded from a Singapore secondary-school student's account and list the things the student must do or attend.
Keep: homework/assignments/forms to hand in (kind "due"), tests/quizzes/exams (kind "test"), school activities with a date (kind "event").
Ignore: chit-chat, optional meeting links, other students' absences, announcements with nothing to do.
Resolve relative dates ("this Friday", "next Monday", "tomorrow") from the message time, which is Singapore time. If the date is vague or TBC, give your best guess with "unsure": true; if there is no date at all, skip it. Skip anything whose date has already passed.
If an item is the same task as one in EXISTING (same subject and title, maybe a new date), reuse that id.
Reply with JSON only, no other text: {"items":[{"id":"teams-<short-slug>","kind":"due|test|event","title":"<under 10 words>","subject":"<e.g. Physics or empty>","start":"YYYY-MM-DD","end":"YYYY-MM-DD","time":"HH:MM or null","unsure":true|false,"note":"<1-2 sentences: what to do + who posted, where, when>"}]}`;
  const user = `MESSAGE TIME (Singapore): ${sentSg}
EXISTING: ${JSON.stringify(existing).slice(0, 4000)}
SUBJECT: ${subject}
MESSAGE:
${body}`;
  const res = await fetch("https://api.anthropic.com/v1/messages", {
    method: "POST",
    headers: {
      "x-api-key": ANTHROPIC_KEY,
      "anthropic-version": "2023-06-01",
      "content-type": "application/json",
    },
    body: JSON.stringify({ model: AI_MODEL, max_tokens: 1200, system, messages: [{ role: "user", content: user }] }),
  });
  if (!res.ok) throw new Error(`AI error ${res.status}: ${(await res.text()).slice(0, 200)}`);
  const data = await res.json();
  const text: string = (data?.content ?? []).map((c: any) => c?.text ?? "").join("");
  const json = JSON.parse(text.slice(text.indexOf("{"), text.lastIndexOf("}") + 1));
  return Array.isArray(json?.items) ? json.items : [];
}

// ---------- checks the rules do on the AI's answer ----------
function clean(raw: any, sentAt: Date, teamsLink: string): Item | null {
  const dateRe = /^\d{4}-\d{2}-\d{2}/;
  if (!raw || typeof raw.title !== "string" || !dateRe.test(String(raw.start ?? ""))) return null;
  const kind = ["due", "test", "event"].includes(raw.kind) ? raw.kind : "due";
  const start = String(raw.start).slice(0, 10);
  const end = dateRe.test(String(raw.end ?? "")) ? String(raw.end).slice(0, 10) : start;
  const today = ymd(sgNow());
  if (end < today) return null; // already over
  const sentDay = ymd(new Date(sentAt.getTime() + 8 * 3600 * 1000));
  let unsure = raw.unsure === true;
  const max = new Date(sgNow().getTime() + 200 * 86400000);
  if (start < sentDay || start > ymd(max)) unsure = true; // odd date: flag it
  const time = typeof raw.time === "string" && /^\d{1,2}:\d{2}$/.test(raw.time) ? raw.time : null;
  const title = raw.title.trim().slice(0, 80);
  return {
    id: typeof raw.id === "string" && /^teams-[a-z0-9-]{3,80}$/.test(raw.id) ? raw.id : `teams-${slug(`${title}-${start}`)}`,
    kind,
    title,
    subject: typeof raw.subject === "string" ? raw.subject.slice(0, 40) : "",
    start,
    end: end < start ? start : end,
    time,
    unsure,
    note: typeof raw.note === "string" ? raw.note.slice(0, 400) : "",
    teams: teamsLink,
  };
}

async function log(userId: string, subject: string, status: string, found = 0) {
  await db("inbound_log", { method: "POST", body: JSON.stringify({ user_id: userId, subject, status, found }) });
}

// ---------- handler ----------
Deno.serve(async (req) => {
  const url = new URL(req.url);
  if (!INBOUND_SECRET || url.searchParams.get("key") !== INBOUND_SECRET) {
    return new Response("forbidden", { status: 403 });
  }
  if (req.method !== "POST") return new Response("ok");

  let payload: any;
  try {
    payload = await req.json();
  } catch {
    return new Response("bad request", { status: 400 });
  }

  const code = findCode(payload);
  if (!code) return new Response("no inbox code", { status: 200 });
  const userRes = await db(`user_inboxes?code=eq.${code}&select=user_id`);
  const rows = await userRes.json();
  const userId: string | undefined = rows?.[0]?.user_id;
  if (!userId) return new Response("unknown inbox", { status: 200 });

  const { subject, body, sentAt } = messageText(payload);
  const channel = subject.replace(/^\[teams\]\s*/i, "").slice(0, 80);
  const teamsLink = /(https:\/\/teams\.(?:microsoft\.com|cloud\.microsoft)\/[^\s"<>]+)/.exec(body)?.[1] ?? "";

  if (!looksRelevant(subject, body)) {
    await log(userId, subject, "skipped: no deadline words");
    return new Response("skipped");
  }

  // Existing upcoming items, so the AI can update instead of duplicating.
  const exRes = await db(`teams_items?user_id=eq.${userId}&select=id,data`);
  const exRows: any[] = (await exRes.json()) ?? [];
  const existing = exRows.map((r) => ({
    id: r.id,
    title: r.data?.title ?? "",
    start: r.data?.start ?? "",
    subject: r.data?.subject ?? "",
  }));

  let items: Item[] = [];
  let status = "";
  try {
    const ai = await aiExtract(subject, body, sentAt, existing);
    if (ai === null) {
      items = rulesExtract(subject, body, sentAt, channel);
      status = "rules";
    } else {
      items = ai.map((r) => clean(r, sentAt, teamsLink)).filter((x): x is Item => x !== null);
      status = `ai:${AI_MODEL}`;
    }
  } catch (e) {
    items = rulesExtract(subject, body, sentAt, channel);
    status = `rules (AI failed: ${String(e).slice(0, 80)})`;
  }

  if (items.length) {
    const up = await db("teams_items?on_conflict=user_id,id", {
      method: "POST",
      headers: { Prefer: "resolution=merge-duplicates" },
      body: JSON.stringify(items.map((it) => ({ user_id: userId, id: it.id, data: it, updated_at: new Date().toISOString() }))),
    });
    if (!up.ok) status += ` save failed ${up.status}`;
  }
  await log(userId, subject, status, items.length);
  return new Response(JSON.stringify({ found: items.length }), { headers: { "Content-Type": "application/json" } });
});
