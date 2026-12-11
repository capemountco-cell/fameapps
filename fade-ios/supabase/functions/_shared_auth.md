Both FADE functions are deployed with verify_jwt = true and additionally call
/auth/v1/user with the caller's token, so only signed-in FADE users reach the
paid APIs. OPENAI_API_KEY and ELEVENLABS_API_KEY are Supabase Edge Function
secrets; they never reach the device.
