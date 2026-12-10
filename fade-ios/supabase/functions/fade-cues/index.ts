// fade-cues: makes sure every coaching cue line exists as ElevenLabs audio in
// Supabase Storage (bucket "fade-cues") and returns a manifest the iOS app
// downloads once and caches for offline use.
//
// POST { voice?: string, cues: [{ id: string, text: string }] }
// -> { voice, manifest: [{ id, url, hash, bytes }], generated: n, pending: [ids] }
//
// Files are content-addressed (hash of voice + model + text) so changing a
// line regenerates only that line. At most MAX_GENERATE lines are generated
// per call to stay inside the function time limit; the app calls again until
// "pending" is empty.

import { createClient } from "jsr:@supabase/supabase-js@2";

const BUCKET = "fade-cues";
const MODEL = "eleven_multilingual_v2";
const DEFAULT_VOICE = "JBFqnCBsd6RMkjVDRZzb"; // ElevenLabs premade voice "George"
const MAX_CUES = 120;
const MAX_TEXT = 220;
const MAX_GENERATE = 12;

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
}

async function sha(text: string) {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, "0")).join("").slice(0, 16);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL")!;
  const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const eleven = Deno.env.get("ELEVENLABS_API_KEY");

  // Signed-in users only.
  const authHeader = req.headers.get("Authorization") ?? "";
  const userClient = createClient(url, anon, { global: { headers: { Authorization: authHeader } } });
  const { data: userData, error: userErr } = await userClient.auth.getUser();
  if (userErr || !userData?.user) return json({ error: "unauthorized" }, 401);

  let body: { voice?: string; cues?: { id: string; text: string }[] };
  try { body = await req.json(); } catch { return json({ error: "bad_json" }, 400); }
  const voice = (body.voice && /^[A-Za-z0-9]{10,40}$/.test(body.voice)) ? body.voice : DEFAULT_VOICE;
  const cues = Array.isArray(body.cues) ? body.cues : [];
  if (cues.length === 0 || cues.length > MAX_CUES) return json({ error: "bad_cue_count" }, 400);
  for (const c of cues) {
    if (typeof c?.id !== "string" || !/^[a-z0-9_]{1,60}$/.test(c.id)) return json({ error: "bad_cue_id", id: c?.id }, 400);
    if (typeof c?.text !== "string" || c.text.length < 1 || c.text.length > MAX_TEXT) return json({ error: "bad_cue_text", id: c.id }, 400);
  }

  const admin = createClient(url, service);
  const folder = `v1/${voice}`;
  const { data: existing, error: listErr } = await admin.storage.from(BUCKET).list(folder, { limit: 1000 });
  if (listErr) return json({ error: "storage_list_failed", detail: listErr.message }, 500);
  const have = new Map((existing ?? []).map((f) => [f.name, (f.metadata as { size?: number } | null)?.size ?? 0]));

  const manifest: { id: string; url: string; hash: string; bytes: number }[] = [];
  const pending: string[] = [];
  let generated = 0;
  const errors: { id: string; status: number }[] = [];

  for (const c of cues) {
    const hash = await sha(`${voice}|${MODEL}|${c.text}`);
    const name = `${c.id}-${hash}.mp3`;
    const path = `${folder}/${name}`;
    const publicUrl = admin.storage.from(BUCKET).getPublicUrl(path).data.publicUrl;
    if (have.has(name)) { manifest.push({ id: c.id, url: publicUrl, hash, bytes: have.get(name)! }); continue; }
    if (!eleven || generated >= MAX_GENERATE) { pending.push(c.id); continue; }

    const r = await fetch(`https://api.elevenlabs.io/v1/text-to-speech/${voice}?output_format=mp3_44100_128`, {
      method: "POST",
      headers: { "xi-api-key": eleven, "Content-Type": "application/json", Accept: "audio/mpeg" },
      body: JSON.stringify({
        text: c.text,
        model_id: MODEL,
        voice_settings: { stability: 0.55, similarity_boost: 0.75, style: 0.15, use_speaker_boost: true, speed: 1.05 },
      }),
    });
    if (!r.ok) { errors.push({ id: c.id, status: r.status }); pending.push(c.id); await r.body?.cancel(); continue; }
    const audio = new Uint8Array(await r.arrayBuffer());
    const { error: upErr } = await admin.storage.from(BUCKET).upload(path, audio, { contentType: "audio/mpeg", upsert: true });
    if (upErr) { errors.push({ id: c.id, status: 500 }); pending.push(c.id); continue; }
    generated++;
    manifest.push({ id: c.id, url: publicUrl, hash, bytes: audio.length });
  }

  return json({ voice, model: MODEL, manifest, generated, pending, errors });
});
