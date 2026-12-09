// Receives a visitor's equipment recommendation from the /tips page. It is saved as "pending" and appears
// on the page only after the admin approves it. A visitor can send up to 3 a day (by salted IP hash; the IP
// is never stored). The optional photo is uploaded by the browser to the "reviews" bucket first (under u/);
// only its URL arrives here.
import { createHash } from "node:crypto";
import { notify } from "./_notify.js";

const clip = (v, n) => String(v ?? "").replace(/\s+/g, " ").trim().slice(0, n);

export default async function handler(req, res) {
  if (req.method !== "POST") return res.status(405).json({ code: "method" });
  const { VITE_SUPABASE_URL: url, VITE_SUPABASE_ANON_KEY: key, VISIT_SECRET, IP_SALT } = process.env;
  if (!url || !key || !VISIT_SECRET || !IP_SALT) return res.status(500).json({ code: "not_configured" });

  let b = {};
  try { b = (typeof req.body === "string" ? JSON.parse(req.body || "{}") : req.body) || {}; } catch {}
  if (b.website) return res.status(200).json({ ok: true }); // hidden field filled in: a bot
  if (b.agree !== true) return res.status(400).json({ code: "consent" });
  const name = clip(b.name, 40), product = clip(b.product, 80);
  const body = String(b.body ?? "").trim().slice(0, 500);
  let link = clip(b.link, 300);
  if (link && !/^https?:\/\/[^\s]+$/i.test(link)) link = "";
  const photo = String(b.photo ?? "");
  const photoOk = !photo || photo.startsWith(`${url}/storage/v1/object/public/reviews/u/`);
  if (!name || product.length < 2 || body.length < 5 || !photoOk) return res.status(400).json({ code: "missing" });

  const ip = String(req.headers["x-forwarded-for"] || req.socket?.remoteAddress || "").split(",")[0].trim() || "unknown";
  const ipHash = createHash("sha256").update(IP_SALT + "t:" + ip).digest("hex");

  const r = await fetch(`${url}/rest/v1/rpc/submit_tip_rec`, {
    method: "POST",
    headers: { apikey: key, Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
    body: JSON.stringify({ p_secret: VISIT_SECRET, p_ip_hash: ipHash, p_name: name, p_product: product, p_body: body,
      p_link: link || null, p_photo: photo || null }),
  });
  if (r.ok) { await notify("ARTRIKO: המלצת ציוד חדשה", "יש המלצת ציוד חדשה מגולש, שמחכה לאישור בפאנל הניהול."); return res.status(200).json({ ok: true }); }
  const t = await r.text();
  if (/too_many/.test(t)) return res.status(429).json({ code: "too_many" });
  console.error("submit_tip_rec", r.status, t.slice(0, 300));
  return res.status(502).json({ code: "failed" });
}
