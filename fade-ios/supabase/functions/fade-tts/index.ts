// fade-tts: speaks the live guide's lines with ElevenLabs.
// POST { text } -> streamed raw PCM16, 24 kHz, mono (application/octet-stream)
// The app plays the bytes as they arrive, so the first words are heard in a
// few hundred milliseconds. The ElevenLabs key stays here.

const VOICE = "JBFqnCBsd6RMkjVDRZzb"; // ElevenLabs premade voice "George" (same as the cue audio)
const MODEL = "eleven_flash_v2_5";
const MAX_TEXT = 600;

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const key = Deno.env.get("ELEVENLABS_API_KEY");
  if (!key) return json({ error: "not_configured" }, 503);

  // Internal MVP: no sign-in. The function gateway (verify_jwt) still
  // requires the project's anon key, which the app ships with.
  let body: { text?: string };
  try { body = await req.json(); } catch { return json({ error: "bad_json" }, 400); }
  const text = String(body.text ?? "").trim();
  if (text.length < 1 || text.length > MAX_TEXT) return json({ error: "bad_text" }, 400);

  const r = await fetch(`https://api.elevenlabs.io/v1/text-to-speech/${VOICE}/stream?output_format=pcm_24000&optimize_streaming_latency=3`, {
    method: "POST",
    headers: { "xi-api-key": key, "Content-Type": "application/json", Accept: "audio/pcm" },
    body: JSON.stringify({
      text,
      model_id: MODEL,
      voice_settings: { stability: 0.5, similarity_boost: 0.75, style: 0.2, use_speaker_boost: true, speed: 1.05 },
    }),
  });
  if (!r.ok || !r.body) {
    const detail = (await r.text()).slice(0, 300);
    return json({ error: "tts_failed", status: r.status, detail }, 502);
  }
  return new Response(r.body, { headers: { ...cors, "Content-Type": "application/octet-stream", "Cache-Control": "no-store" } });
});
