// fade-video: personalised step videos for beginner mode.
//
// The app uploads 3-5 likeness photos (the head of the person being cut and
// the cutter's clippers in hand). For each step of an easy haircut we ask
// Seedance (Replicate) for a short first-person, bird's-eye clip of those
// clippers cutting that head. Finished clips are copied into private Storage
// (Replicate output links expire) and served back as signed URLs.
//
// POST { action: "upload_photo", kit_id, slot, image_base64 }
// POST { action: "generate", kit_id, style_id, subject, steps: [{ id, action }], force? }
// POST { action: "status", kit_id, style_id }
// POST { action: "delete_kit", kit_id }
//
// kit_id is a random UUID made on the device (one per person). Photos and
// videos are never public; the Replicate token stays here.

import { createClient } from "jsr:@supabase/supabase-js@2";

const MODEL = "bytedance/seedance-2.0-fast";
const PHOTO_BUCKET = "fade-likeness";
const VIDEO_BUCKET = "fade-videos";
const HEAD_SLOTS = ["top", "back", "left", "right", "front"];
const SLOTS = [...HEAD_SLOTS, "clippers"];
const MAX_STEPS = 10;
const MAX_ACTION = 400;
const MAX_JOBS_PER_KIT_PER_DAY = 40;
const MAX_JOBS_PER_DAY = 400;
const MAX_FINALIZE_PER_CALL = 4;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ID = /^[a-z0-9_]{1,60}$/;

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
}

type Job = {
  id: string; kit_id: string; style_id: string; step_id: string; prediction_id: string | null;
  status: string; video_path: string | null; error: string | null; created_at: string;
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  const token = Deno.env.get("REPLICATE_API_TOKEN");
  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

  // Internal MVP: no sign-in. The function gateway (verify_jwt) still
  // requires the project's anon key, which the app ships with.
  let body: Record<string, any>;
  try { body = await req.json(); } catch { return json({ error: "bad_json" }, 400); }
  const action = String(body.action ?? "");

  if (action === "schema") {
    if (!token) return json({ error: "not_configured" }, 503);
    const r = await fetch(`https://api.replicate.com/v1/models/${MODEL}`, { headers: { Authorization: `Bearer ${token}` } });
    const j = await r.json();
    return json(j?.latest_version?.openapi_schema?.components?.schemas ?? {});
  }

  const kit = String(body.kit_id ?? "");
  if (!UUID.test(kit)) return json({ error: "bad_kit_id" }, 400);

  // ---- upload_photo ------------------------------------------------------
  if (action === "upload_photo") {
    const slot = String(body.slot ?? "");
    if (!SLOTS.includes(slot)) return json({ error: "bad_slot" }, 400);
    let bytes: Uint8Array;
    try { bytes = Uint8Array.from(atob(String(body.image_base64 ?? "")), (c) => c.charCodeAt(0)); }
    catch { return json({ error: "bad_image" }, 400); }
    if (bytes.length < 2000 || bytes.length > 6_000_000 || bytes[0] !== 0xff || bytes[1] !== 0xd8) {
      return json({ error: "bad_image", detail: "JPEG between 2 KB and 6 MB expected" }, 400);
    }
    const { error } = await admin.storage.from(PHOTO_BUCKET).upload(`${kit}/${slot}.jpg`, bytes, { contentType: "image/jpeg", upsert: true });
    if (error) return json({ error: "upload_failed", detail: error.message }, 500);
    return json({ ok: true, slot });
  }

  // ---- delete_kit --------------------------------------------------------
  if (action === "delete_kit") {
    await admin.storage.from(PHOTO_BUCKET).remove(SLOTS.map((s) => `${kit}/${s}.jpg`));
    const { data: jobs } = await admin.from("fade_video_jobs").select("video_path").eq("kit_id", kit);
    const paths = (jobs ?? []).map((j: { video_path: string | null }) => j.video_path).filter((p): p is string => !!p);
    if (paths.length) await admin.storage.from(VIDEO_BUCKET).remove(paths);
    await admin.from("fade_video_jobs").delete().eq("kit_id", kit);
    return json({ ok: true, removed_videos: paths.length });
  }

  const style = String(body.style_id ?? "");
  if (!ID.test(style)) return json({ error: "bad_style_id" }, 400);

  // ---- generate ----------------------------------------------------------
  if (action === "generate") {
    if (!token) return json({ error: "not_configured", detail: "REPLICATE_API_TOKEN is not set" }, 503);
    const steps: { id: string; action: string }[] = Array.isArray(body.steps) ? body.steps : [];
    if (steps.length === 0 || steps.length > MAX_STEPS) return json({ error: "bad_step_count" }, 400);
    for (const s of steps) {
      if (typeof s?.id !== "string" || !ID.test(s.id)) return json({ error: "bad_step_id" }, 400);
      if (typeof s?.action !== "string" || s.action.length < 4 || s.action.length > MAX_ACTION) return json({ error: "bad_step_action", id: s.id }, 400);
    }
    const subject = body.subject === "adult" ? "adult" : "child";
    const force = body.force === true;

    // Which likeness photos exist?
    const { data: files, error: listErr } = await admin.storage.from(PHOTO_BUCKET).list(kit, { limit: 20 });
    if (listErr) return json({ error: "storage_list_failed", detail: listErr.message }, 500);
    const have = new Set((files ?? []).map((f) => f.name.replace(/\.jpg$/, "")));
    const heads = HEAD_SLOTS.filter((s) => have.has(s));
    if (!have.has("clippers") || heads.length < 2) {
      return json({ error: "need_photos", detail: "Need the clippers photo and at least 2 head photos", have: [...have] }, 400);
    }
    const refSlots = [...heads.slice(0, 4), "clippers"];
    const refs: string[] = [];
    for (const s of refSlots) {
      const { data, error } = await admin.storage.from(PHOTO_BUCKET).createSignedUrl(`${kit}/${s}.jpg`, 3 * 3600);
      if (error || !data) return json({ error: "sign_failed", detail: error?.message }, 500);
      refs.push(data.signedUrl);
    }

    // Spend guards.
    const since = new Date(Date.now() - 24 * 3600 * 1000).toISOString();
    const { count: kitCount } = await admin.from("fade_video_jobs").select("id", { count: "exact", head: true })
      .eq("kit_id", kit).gte("created_at", since);
    const { count: allCount } = await admin.from("fade_video_jobs").select("id", { count: "exact", head: true })
      .gte("created_at", since);

    const { data: existing } = await admin.from("fade_video_jobs").select("*").eq("kit_id", kit).eq("style_id", style);
    const latest = new Map<string, Job>();
    for (const j of (existing ?? []) as Job[]) {
      const prev = latest.get(j.step_id);
      if (!prev || prev.created_at < j.created_at) latest.set(j.step_id, j);
    }

    let budgetKit = MAX_JOBS_PER_KIT_PER_DAY - (kitCount ?? 0);
    let budgetAll = MAX_JOBS_PER_DAY - (allCount ?? 0);
    const started: string[] = [];
    const skipped: string[] = [];
    const errors: { id: string; detail: string }[] = [];
    const headRefs = heads.slice(0, 4).map((_, i) => `[Image${i + 1}]`).join(", ");
    const clipRef = `[Image${refSlots.length}]`;

    for (const s of steps) {
      const prev = latest.get(s.id);
      if (prev && !force && ["starting", "processing", "succeeded"].includes(prev.status)) { skipped.push(s.id); continue; }
      if (budgetKit <= 0 || budgetAll <= 0) { errors.push({ id: s.id, detail: "daily_limit" }); continue; }
      const prompt = buildPrompt(s.action, subject, headRefs, clipRef);
      const r = await fetch(`https://api.replicate.com/v1/models/${MODEL}/predictions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify({
          input: {
            prompt,
            reference_images: refs,
            duration: 5,
            resolution: "720p",
            aspect_ratio: "9:16",
            generate_audio: false,
          },
        }),
      });
      const text = await r.text();
      if (!r.ok) { errors.push({ id: s.id, detail: `replicate ${r.status}: ${text.slice(0, 300)}` }); continue; }
      const p = JSON.parse(text);
      await admin.from("fade_video_jobs").insert({
        kit_id: kit, style_id: style, step_id: s.id, prediction_id: p.id, model: MODEL,
        status: p.status === "processing" ? "processing" : "starting",
      });
      budgetKit--; budgetAll--;
      started.push(s.id);
    }
    return json({ started, skipped, errors, model: MODEL });
  }

  // ---- status ------------------------------------------------------------
  if (action === "status") {
    const { data: rows, error } = await admin.from("fade_video_jobs").select("*").eq("kit_id", kit).eq("style_id", style)
      .order("created_at", { ascending: false });
    if (error) return json({ error: "db_failed", detail: error.message }, 500);
    const latest = new Map<string, Job>();
    for (const j of (rows ?? []) as Job[]) if (!latest.has(j.step_id)) latest.set(j.step_id, j);

    let finalized = 0;
    for (const j of latest.values()) {
      if (!["starting", "processing"].includes(j.status) || !j.prediction_id || !token) continue;
      if (finalized >= MAX_FINALIZE_PER_CALL) break;
      const r = await fetch(`https://api.replicate.com/v1/predictions/${j.prediction_id}`, { headers: { Authorization: `Bearer ${token}` } });
      if (!r.ok) { await r.body?.cancel(); continue; }
      const p = await r.json();
      if (p.status === "succeeded") {
        const url = Array.isArray(p.output) ? p.output[0] : p.output;
        if (typeof url !== "string") { j.status = "failed"; j.error = "no_output"; }
        else {
          const v = await fetch(url);
          if (!v.ok) continue; // try again next poll
          const bytes = new Uint8Array(await v.arrayBuffer());
          const path = `${kit}/${style}/${j.step_id}-${j.id.slice(0, 8)}.mp4`;
          const { error: upErr } = await admin.storage.from(VIDEO_BUCKET).upload(path, bytes, { contentType: "video/mp4", upsert: true });
          if (upErr) continue;
          j.status = "succeeded"; j.video_path = path; j.error = null;
          finalized++;
        }
      } else if (p.status === "failed" || p.status === "canceled") {
        j.status = p.status; j.error = String(p.error ?? p.status).slice(0, 500);
      } else {
        j.status = p.status === "processing" ? "processing" : "starting";
      }
      await admin.from("fade_video_jobs").update({ status: j.status, video_path: j.video_path, error: j.error, updated_at: new Date().toISOString() }).eq("id", j.id);
    }

    const out = [];
    for (const j of latest.values()) {
      let url: string | null = null;
      if (j.status === "succeeded" && j.video_path) {
        const { data } = await admin.storage.from(VIDEO_BUCKET).createSignedUrl(j.video_path, 12 * 3600);
        url = data?.signedUrl ?? null;
      }
      out.push({ step_id: j.step_id, status: j.status, url, error: j.error, version: j.id });
    }
    return json({ jobs: out });
  }

  return json({ error: "unknown_action" }, 400);
});

function buildPrompt(action: string, subject: string, headRefs: string, clipRef: string) {
  const who = subject === "adult" ? "an adult" : "a child";
  return [
    "First-person point of view of the person doing the haircut: the camera looks straight down from just above and behind the head (bird's-eye view).",
    `The person getting the haircut is ${who} sitting still on a chair with a cape around the shoulders. They are the person in ${headRefs}: keep the same hair colour, hair length, hair texture and head shape.`,
    `The cutter's own hands are in frame holding the electric clippers from ${clipRef} (same model and colour).`,
    `Action: ${action}`,
    "Slow, steady, careful movements. Realistic home setting and soft daylight. Calm instructional video.",
    "No text, no captions, no logos, no blood or injury.",
  ].join(" ");
}
