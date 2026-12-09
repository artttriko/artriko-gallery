// Sends the owner a push notification (and an email) when something new waits for approval.
// Uses ntfy.sh: no account needed. Set NTFY_TOPIC (a long random secret) in Vercel, and optionally NOTIFY_EMAIL.
// The message never includes what the visitor wrote or any personal detail, only that something is waiting.
export async function notify(title, message) {
  const { NTFY_TOPIC: topic, NOTIFY_EMAIL: email } = process.env;
  if (!topic) return;
  try {
    const body = { topic, title, message, click: "https://artriko.art/", tags: ["bell"], priority: 3 };
    if (email) body.email = email;
    const ctl = new AbortController();
    const t = setTimeout(() => ctl.abort(), 2500);
    await fetch("https://ntfy.sh/", { method: "POST", body: JSON.stringify(body), signal: ctl.signal });
    clearTimeout(t);
  } catch (e) { /* a failed notification must never fail the submission */ }
}
