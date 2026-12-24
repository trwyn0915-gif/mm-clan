import { createClient } from "npm:@supabase/supabase-js@2.120.1";

const SUPABASE_URL = "https://nnvcwtwmmhmaivkmunkv.supabase.co";
const SUPABASE_PUBLIC_KEY = "sb_publishable_D-OsVMVlwlmNIo4aNkyyAA_XEGhJ9mP";
const ALLOWED_ORIGIN = "https://mmworld.runs-at.dev";
const BUCKET = "mm-market-images";
const MAX_FILE_SIZE = 5 * 1024 * 1024;

const cors = (origin: string | null) => ({
  "Access-Control-Allow-Origin": origin === ALLOWED_ORIGIN ? ALLOWED_ORIGIN : "null",
  "Vary": "Origin",
  "Content-Type": "application/json; charset=utf-8",
  "Cache-Control": "no-store",
});

const json = (origin: string | null, body: Record<string, unknown>, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: cors(origin) });

function detectImage(bytes: Uint8Array): { mime: string; ext: string } | null {
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff)
    return { mime: "image/jpeg", ext: "jpg" };
  if (bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e &&
      bytes[3] === 0x47 && bytes[4] === 0x0d && bytes[5] === 0x0a &&
      bytes[6] === 0x1a && bytes[7] === 0x0a)
    return { mime: "image/png", ext: "png" };
  if (bytes.length >= 6) {
    const sig = new TextDecoder().decode(bytes.slice(0, 6));
    if (sig === "GIF87a" || sig === "GIF89a") return { mime: "image/gif", ext: "gif" };
  }
  if (bytes.length >= 12) {
    const riff = new TextDecoder().decode(bytes.slice(0, 4));
    const webp = new TextDecoder().decode(bytes.slice(8, 12));
    if (riff === "RIFF" && webp === "WEBP") return { mime: "image/webp", ext: "webp" };
  }
  return null;
}

Deno.serve(async (req: Request) => {
  const origin = req.headers.get("origin");
  if (req.method === "OPTIONS") {
    if (origin !== ALLOWED_ORIGIN) return new Response(null, { status: 403 });
    return new Response(null, { status: 204, headers: {
      "Access-Control-Allow-Origin": ALLOWED_ORIGIN,
      "Access-Control-Allow-Methods": "POST, OPTIONS",
      "Vary": "Origin",
      "Access-Control-Max-Age": "600",
    }});
  }
  if (origin !== ALLOWED_ORIGIN) return json(origin, { error: "market_upload_origin_denied" }, 403);
  if (req.method !== "POST") return json(origin, { error: "market_upload_method_not_allowed" }, 405);

  const url = new URL(req.url);
  if (url.searchParams.get("apikey") !== SUPABASE_PUBLIC_KEY)
    return json(origin, { error: "market_upload_api_key_invalid" }, 401);

  const length = Number(req.headers.get("content-length") || 0);
  if (length > MAX_FILE_SIZE + 65536)
    return json(origin, { error: "market_upload_too_large" }, 413);

  try {
    if (!(req.headers.get("content-type") || "").toLowerCase().startsWith("multipart/form-data"))
      return json(origin, { error: "market_upload_invalid_request" }, 400);

    const form = await req.formData();
    const token = form.get("access_token");
    const file = form.get("image");
    if (typeof token !== "string" || token.length < 20 || token.length > 8192 || !(file instanceof File))
      return json(origin, { error: "market_upload_auth_or_file_missing" }, 400);
    if (file.size <= 0 || file.size > MAX_FILE_SIZE)
      return json(origin, { error: "market_upload_too_large" }, 413);

    const bytes = new Uint8Array(await file.arrayBuffer());
    const detected = detectImage(bytes);
    if (!detected || file.type !== detected.mime)
      return json(origin, { error: "market_upload_invalid_image" }, 415);

    const userClient = createClient(SUPABASE_URL, SUPABASE_PUBLIC_KEY, {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
      global: { headers: { Authorization: "Bearer " + token } },
    });
    const { data: userData, error: authError } = await userClient.auth.getUser(token);
    const userId = userData?.user?.id;
    if (authError || !userId)
      return json(origin, { error: "market_upload_session_invalid" }, 401);

    const path = userId + "/" + crypto.randomUUID() + "." + detected.ext;
    const { data, error } = await userClient.storage.from(BUCKET).upload(path, bytes, {
      contentType: detected.mime,
      cacheControl: "3600",
      upsert: false,
    });
    if (error) {
      console.error("MM marketplace image storage upload failed", error.message);
      return json(origin, { error: "market_upload_storage_failed" }, 502);
    }
    return json(origin, { path: data.path });
  } catch (error) {
    console.error("MM marketplace image upload handler failed", error);
    return json(origin, { error: "market_upload_internal_error" }, 500);
  }
});
