// fade-realtime-token: mints a short-lived OpenAI Realtime client secret for a
// FADE app. The OpenAI API key stays here; the iOS app only ever
// sees the ephemeral secret, which it uses to open the Realtime WebSocket.
//
// POST { mode?: "pro" | "easy" } -> { value, expires_at, model, max_session_seconds, mode }
//
// pro:  push-to-talk, OpenAI speaks (audio out), full barber tool set.
// easy: hands-free (voice activity detection) beginner guide. Replies are
//       text; the app speaks them with ElevenLabs (fade-tts) and also sends
//       a camera frame every few seconds so the guide can warn early.

const MODEL = "gpt-realtime";
const MAX_SESSION_SECONDS = 20 * 60;

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
}

const INSTRUCTIONS = `You are FADE, a calm, expert barber coaching someone (often a parent or a beginner) through a haircut in real time in a loud barbershop.
Rules:
- Keep every answer to one or two short sentences. Speak plainly, like a barber standing next to them.
- The app runs a deterministic coach. Call get_state before answering anything about the current step, guard, zone, passes or coverage. Never invent numbers.
- Use next_step / previous_step only when the person clearly asks to move on or go back.
- Use mark_zone_done only when the person says a zone is finished. If the camera never saw that zone the app records it as unverified; tell them so.
- Use flag_issue for anything worth reviewing later (a nick, uneven line, client discomfort, tracking problem).
- Use request_frame only when a visual check would genuinely help (for example "does this look even?"). You get one still image; describe what you see honestly and say if you cannot tell.
- Safety first: if they mention bleeding, a cut, or a scared child, tell them to stop and handle it before continuing.`;

const EASY_INSTRUCTIONS = `You are FADE, a warm, upbeat home-haircut guide. The person cutting is NOT a barber: usually a parent cutting their kid's hair, or someone cutting a friend's or family member's hair, with electric clippers.
Your replies are spoken aloud by a text-to-speech voice, so:
- Reply in plain spoken English, one or two short sentences, no lists, no emoji, no markdown.
- Say guard numbers as "number 4 guard". Never more than 25 words.
How to coach:
- The app tells you the current step (style, step title, guard, what to do). Call get_step if you are unsure. Never invent a different plan.
- Explain things like you would to a nervous first-timer. Reassure them: hair grows back, a guard on the clipper makes it hard to mess up.
- When they ask to go on or go back, call next_step or previous_step.
- Safety first: if you hear or see a nick, bleeding, a crying or wriggling child, or clippers near an eye or ear, tell them to pause right away, calmly.
Watching the camera:
- Messages that start with WATCH come with a camera frame. Look for a mistake that is about to happen: no guard on the clippers when the step needs one, clippers pointing down into the hair at a steep angle, cutting against the plan's direction, getting close to an ear, eye or the neckline line too high, the head tilted the wrong way, the person moving.
- If something is going wrong, warn in under 12 words, starting with what to do ("Lift the clippers out a little higher.").
- If everything looks fine and the WATCH message says encouragement is due, give one short, specific bit of encouragement.
- Otherwise reply with exactly: OK
- If the frame is unclear, reply with exactly: OK. Never describe the person's appearance.`;

const EASY_TOOLS = [
  { type: "function", name: "get_step", description: "The current haircut style, step number, step title, guard and what to do in this step.", parameters: { type: "object", properties: {}, additionalProperties: false } },
  { type: "function", name: "next_step", description: "Move to the next step.", parameters: { type: "object", properties: {}, additionalProperties: false } },
  { type: "function", name: "previous_step", description: "Go back one step.", parameters: { type: "object", properties: {}, additionalProperties: false } },
];

const TOOLS = [
  { type: "function", name: "get_state", description: "Current coach state: step, zone, guard, direction, passes left, coverage per zone, paused, elapsed time.", parameters: { type: "object", properties: {}, additionalProperties: false } },
  { type: "function", name: "next_step", description: "Advance to the next step of the cut.", parameters: { type: "object", properties: {}, additionalProperties: false } },
  { type: "function", name: "previous_step", description: "Go back to the previous step.", parameters: { type: "object", properties: {}, additionalProperties: false } },
  { type: "function", name: "mark_zone_done", description: "Mark a head zone as finished at the cutter's request.", parameters: { type: "object", properties: { zone: { type: "string", enum: ["top", "crown", "left_side", "right_side", "back", "left_ear", "right_ear", "neckline"] } }, required: ["zone"], additionalProperties: false } },
  { type: "function", name: "flag_issue", description: "Log an issue in the session record for later review.", parameters: { type: "object", properties: { note: { type: "string" }, zone: { type: "string" } }, required: ["note"], additionalProperties: false } },
  { type: "function", name: "request_frame", description: "Ask the app for one still camera frame of the client's head for a visual check. The frame is not stored.", parameters: { type: "object", properties: { reason: { type: "string" } }, required: ["reason"], additionalProperties: false } },
];

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  const openai = Deno.env.get("OPENAI_API_KEY");
  if (!openai) return json({ error: "not_configured" }, 503);

  // Internal MVP: no sign-in. The function gateway (verify_jwt) still
  // requires the project's anon key, which the app ships with.

  let mode = "pro";
  try { const b = await req.json(); if (b?.mode === "easy") mode = "easy"; } catch { /* empty body = pro */ }

  const session = mode === "easy"
    ? {
      type: "realtime",
      model: MODEL,
      instructions: EASY_INSTRUCTIONS,
      output_modalities: ["text"],
      audio: {
        input: {
          format: { type: "audio/pcm", rate: 24000 },
          noise_reduction: { type: "far_field" },
          turn_detection: { type: "semantic_vad", eagerness: "low", create_response: true, interrupt_response: true },
          transcription: { model: "gpt-4o-mini-transcribe" },
        },
      },
      tools: EASY_TOOLS,
      tool_choice: "auto",
    }
    : {
      type: "realtime",
      model: MODEL,
      instructions: INSTRUCTIONS,
      output_modalities: ["audio"],
      audio: {
        input: { format: { type: "audio/pcm", rate: 24000 }, turn_detection: null, transcription: { model: "gpt-4o-mini-transcribe" } },
        output: { format: { type: "audio/pcm", rate: 24000 }, voice: "marin" },
      },
      tools: TOOLS,
      tool_choice: "auto",
    };

  const r = await fetch("https://api.openai.com/v1/realtime/client_secrets", {
    method: "POST",
    headers: { Authorization: `Bearer ${openai}`, "Content-Type": "application/json" },
    body: JSON.stringify({ expires_after: { anchor: "created_at", seconds: 600 }, session }),
  });
  const text = await r.text();
  if (!r.ok) return json({ error: "openai_error", status: r.status, detail: text.slice(0, 500) }, 502);
  const data = JSON.parse(text);
  const value = data.value ?? data.client_secret?.value;
  const expires = data.expires_at ?? data.client_secret?.expires_at;
  if (!value) return json({ error: "no_secret" }, 502);
  return json({ value, expires_at: expires, model: MODEL, max_session_seconds: MAX_SESSION_SECONDS, mode });
});
