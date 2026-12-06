// Simon Vivibe TTS API Gateway (Cloudflare Workers, 0 dependencies)
// Secrets (set via Cloudflare API, never commit):
//   VIVIBE_REFRESH_TOKENS : JSON array of Firebase refresh_token strings
//   API_KEY               : Secret API key required via X-API-Key / Bearer / ?key=
//
// Endpoints:
//   GET  /health
//   GET  /v1/voices
//   GET  /tts.mp3?q=<text>&voice=my_review&speed=0.9&key=<API_KEY>
//   POST /v1/tts   (X-API-Key: <API_KEY>, JSON: { text, voice?, speed?, format?: "mp3"|"json" })
//   POST /ocr      (X-API-Key: <API_KEY>, raw image/jpeg body -> JSON { ok, text, engine })

const FIREBASE_API_KEY = "AIzaSyBEfuL7qePYp9WlBFPjVLXLKN5Us6rr6tg";
const FIREBASE_REFRESH_URL = `https://securetoken.googleapis.com/v1/token?key=${FIREBASE_API_KEY}`;
const VIVIBE_RPC_URL = "https://api.lucylab.io/json-rpc";

const VOICES = {
  my_review:          { id: "5AyDN2CpCW1MFNm7g2Qb9A", name: "My Review (cham)", model: "lucyV2" },
  my_review_standard: { id: "vcXEe1p3FxPfpswf3BhwbG", name: "My Review",        model: "lucyV2" },
  hoai_nam:           { id: "8hCU4VeN3b74zsWUDvTH2K", name: "Hoai Nam",         model: "lucyV2" },
  an_nhien:           { id: "q5PHWcYGpPNKAzBt25zdkY", name: "An Nhien",         model: "lucyV2" },
  hung_dung:          { id: "fKyPyzozYVrwQhv728Kf4B", name: "Hung Dung",        model: "lucyV2" },
  chi_mai:            { id: "cLZiqtzLcKYqwYrWJemAJK", name: "Chi Mai",          model: "akiTTS" },
  quoc_khanh:         { id: "iZfLW5F2GNy72XZ3gQc4xE", name: "Quoc Khanh",       model: "lucyV2" },
  thanh_mai:          { id: "oyCEdMyAxLfEccXnucJLLz", name: "Thanh Mai",        model: "lucyV2" },
  minh_dam:           { id: "a9zRq7uxbKU9xZGZZuiXyv", name: "Minh Dam",         model: "lucyV2" },
  quang_anh:          { id: "24oEtXGic7NhDjXzmDbDvt", name: "Quang Anh",        model: "lucyV3" }
};

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET,POST,OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type,Authorization,X-API-Key"
};

// Per-isolate token cache: index -> { token, expMs }
const tokenCache = new Map();
let rrIndex = 0;

function jsonResp(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", ...CORS }
  });
}

function timingSafeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

function checkApiKey(request, url, env) {
  const expected = env.API_KEY;
  if (!expected) return true;
  let provided = request.headers.get("X-API-Key") || url.searchParams.get("key") || "";
  if (!provided) {
    const auth = request.headers.get("Authorization") || "";
    if (auth.toLowerCase().startsWith("bearer ")) provided = auth.slice(7).trim();
  }
  return timingSafeEqual(provided.trim(), expected.trim());
}

function getPool(env) {
  if (!env.VIVIBE_REFRESH_TOKENS) return [];
  try {
    const parsed = JSON.parse(env.VIVIBE_REFRESH_TOKENS);
    return Array.isArray(parsed) ? parsed.filter((t) => typeof t === "string" && t.length > 10) : [];
  } catch (_) {
    return [];
  }
}

async function getIdToken(idx, refreshToken, forceRefresh = false) {
  const now = Date.now();
  const cached = tokenCache.get(idx);
  if (!forceRefresh && cached && cached.expMs > now + 60000) {
    return cached.token;
  }
  const resp = await fetch(FIREBASE_REFRESH_URL, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: `grant_type=refresh_token&refresh_token=${encodeURIComponent(refreshToken)}`
  });
  if (!resp.ok) {
    throw new Error(`Firebase refresh HTTP ${resp.status}`);
  }
  const data = await resp.json();
  const idToken = data.id_token || data.access_token;
  if (!idToken) throw new Error("Missing id_token from Firebase");
  const expiresIn = parseInt(data.expires_in || "3600", 10);
  tokenCache.set(idx, { token: idToken, expMs: now + Math.max(300, expiresIn - 300) * 1000 });
  return idToken;
}

async function generateVivibeTTS(text, voiceKey, speed, env) {
  const pool = getPool(env);
  if (pool.length === 0) throw new Error("No Vivibe accounts configured");

  const v = VOICES[voiceKey] || VOICES.my_review;
  const spd = Math.min(1.5, Math.max(0.6, Number(speed) || 0.9));
  const start = rrIndex++ % pool.length;
  let lastErr = "unknown";

  for (let attempt = 0; attempt < pool.length; attempt++) {
    const idx = (start + attempt) % pool.length;
    try {
      const idToken = await getIdToken(idx, pool[idx], attempt > 0);
      const rpcResp = await fetch(VIVIBE_RPC_URL, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "Authorization": `Bearer ${idToken}`,
          "Origin": "https://www.vivibe.app",
          "Referer": "https://www.vivibe.app/",
          "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/126.0.0.0 Safari/537.36"
        },
        body: JSON.stringify({
          method: "tts",
          input: {
            text: text.trim(),
            userVoiceId: v.id,
            speed: spd,
            model: v.model,
            blockVersion: 0
          }
        })
      });

      if (rpcResp.status === 401 || rpcResp.status === 403 || rpcResp.status === 429) {
        tokenCache.delete(idx);
        lastErr = `Vivibe HTTP ${rpcResp.status} (acc #${idx})`;
        continue;
      }
      if (!rpcResp.ok) {
        lastErr = `Vivibe HTTP ${rpcResp.status}`;
        continue;
      }
      const data = await rpcResp.json();
      if (data.error) {
        tokenCache.delete(idx);
        lastErr = data.error.message || "RPC error";
        continue;
      }
      const audioUrl = data.result && data.result.url;
      if (!audioUrl) {
        lastErr = "Empty audio URL";
        continue;
      }
      return { url: audioUrl, voice: voiceKey in VOICES ? voiceKey : "my_review", accountIndex: idx };
    } catch (e) {
      tokenCache.delete(idx);
      lastErr = e.message || String(e);
    }
  }
  throw new Error(`All ${pool.length} accounts failed: ${lastErr}`);
}

async function handleTTS(text, voiceKey, speed, format, env) {
  const clean = (text || "").trim();
  if (!clean) return jsonResp({ error: "missing_text" }, 400);
  if (clean.length > 600) return jsonResp({ error: "text_too_long", max: 600 }, 400);

  let res;
  try {
    res = await generateVivibeTTS(clean, voiceKey, speed, env);
  } catch (e) {
    return jsonResp({ error: "tts_failed", detail: e.message }, 502);
  }

  if (format === "json") {
    return jsonResp({ ok: true, url: res.url, voice: res.voice, account: res.accountIndex });
  }

  const audioResp = await fetch(res.url, { redirect: "follow" });
  if (!audioResp.ok) {
    return jsonResp({ error: "cdn_fetch_failed", status: audioResp.status }, 502);
  }
  const outHeaders = new Headers(CORS);
  outHeaders.set("Content-Type", audioResp.headers.get("content-type") || "audio/mpeg");
  const cl = audioResp.headers.get("content-length");
  if (cl) outHeaders.set("Content-Length", cl);
  return new Response(audioResp.body, { status: 200, headers: outHeaders });
}

const OCR_PROMPT =
  "Trích xuất toàn bộ chữ trong trang sách của ảnh này theo đúng thứ tự đọc từ trên xuống dưới. " +
  "Giữ đúng dấu tiếng Việt. Bỏ qua thanh trạng thái iPad, số trang, tiêu đề lặp đầu/cuối trang, nút nổi M/R. " +
  "Chỉ trả về đúng nội dung văn bản sách thuần túy, không thêm lời mở đầu, giải thích hay markdown. " +
  "Nếu ảnh không có chữ nào của sách thì trả về đúng chuỗi: EMPTY";

function arrayBufferToBase64(buf) {
  const bytes = new Uint8Array(buf);
  const chunk = 0x8000;
  let binary = "";
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

async function runWorkersAIOcr(imageBytes, mimeType, env) {
  if (!env.AI) throw new Error("AI binding unavailable");
  const b64 = arrayBufferToBase64(imageBytes);
  const dataUri = `data:${mimeType};base64,${b64}`;
  const models = [
    "@cf/meta/llama-4-scout-17b-16e-instruct",
    "@cf/meta/llama-3.2-11b-vision-instruct"
  ];
  let lastErr = "no_model";
  for (const model of models) {
    try {
      const resp = await env.AI.run(model, {
        messages: [
          {
            role: "user",
            content: [
              { type: "text", text: OCR_PROMPT },
              { type: "image_url", image_url: { url: dataUri } }
            ]
          }
        ],
        max_tokens: 1800,
        temperature: 0.1
      });
      const text =
        (resp && typeof resp.response === "string" && resp.response) ||
        (resp && resp.choices && resp.choices[0] && resp.choices[0].message && resp.choices[0].message.content) ||
        "";
      const cleaned = text.trim();
      if (cleaned === "EMPTY") return { text: "", engine: model };
      if (cleaned.length > 0) {
        return { text: cleaned, engine: model };
      }
      lastErr = `${model}: empty`;
    } catch (e) {
      lastErr = `${model}: ${e && e.message ? e.message : String(e)}`;
    }
  }
  throw new Error(lastErr);
}

async function runOcrSpaceFallback(imageBytes, env) {
  const b64 = arrayBufferToBase64(imageBytes);
  const form = new URLSearchParams();
  form.set("base64Image", `data:image/jpeg;base64,${b64}`);
  form.set("language", "vnm");
  form.set("OCREngine", "2");
  form.set("isOverlayRequired", "false");
  const r = await fetch("https://api.ocr.space/parse/image", {
    method: "POST",
    headers: {
      "apikey": env.OCR_SPACE_KEY || "helloworld",
      "Content-Type": "application/x-www-form-urlencoded"
    },
    body: form.toString()
  });
  if (!r.ok) throw new Error(`OCR.space HTTP ${r.status}`);
  const d = await r.json();
  const parsed = d && d.ParsedResults && d.ParsedResults[0] && d.ParsedResults[0].ParsedText;
  if (parsed && parsed.trim().length > 0) {
    return { text: parsed.trim(), engine: "ocr.space" };
  }
  throw new Error((d && d.ErrorMessage && String(d.ErrorMessage)) || "OCR.space empty");
}

async function handleOCR(request, env) {
  if (request.method !== "POST") return jsonResp({ error: "method_not_allowed" }, 405);
  const buf = await request.arrayBuffer();
  if (!buf || buf.byteLength < 500) return jsonResp({ error: "empty_image" }, 400);
  if (buf.byteLength > 2500000) return jsonResp({ error: "image_too_large", max: 2500000 }, 413);
  const ct = (request.headers.get("content-type") || "image/jpeg").split(";")[0].trim();
  const mime = (ct === "image/png" || ct === "image/jpeg" || ct === "image/webp") ? ct : "image/jpeg";

  try {
    const out = await runWorkersAIOcr(buf, mime, env);
    return jsonResp({ ok: true, text: out.text, engine: out.engine });
  } catch (aiErr) {
    try {
      const fb = await runOcrSpaceFallback(buf, env);
      return jsonResp({ ok: true, text: fb.text, engine: fb.engine });
    } catch (fbErr) {
      return jsonResp({ error: "ocr_failed", detail: `${aiErr.message} | ${fbErr.message}` }, 502);
    }
  }
}

export default {
  async fetch(request, env) {
    if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
    const url = new URL(request.url);
    const path = url.pathname;

    if (path === "/" || path === "/health") {
      return jsonResp({
        ok: true,
        service: "simon-vivibe-tts",
        accounts: getPool(env).length,
        voices: Object.keys(VOICES),
        auth_required: Boolean(env.API_KEY),
        ocr_ai: Boolean(env.AI)
      });
    }

    if (path === "/v1/voices") {
      return jsonResp({ voices: VOICES });
    }

    if (path === "/ocr" || path === "/v1/ocr") {
      if (!checkApiKey(request, url, env)) {
        return jsonResp({ error: "unauthorized", message: "Invalid or missing API key" }, 401);
      }
      return handleOCR(request, env);
    }

    if (path === "/tts.mp3" || path === "/v1/tts") {
      if (!checkApiKey(request, url, env)) {
        return jsonResp({ error: "unauthorized", message: "Invalid or missing API key" }, 401);
      }
      if (request.method === "GET") {
        return handleTTS(
          url.searchParams.get("q") || url.searchParams.get("text") || "",
          url.searchParams.get("voice") || "my_review",
          url.searchParams.get("speed") || "0.9",
          url.searchParams.get("format") || "mp3",
          env
        );
      }
      if (request.method === "POST") {
        let body = {};
        try {
          body = await request.json();
        } catch (_) {
          return jsonResp({ error: "invalid_json" }, 400);
        }
        return handleTTS(body.text || body.q || "", body.voice || "my_review", body.speed || 0.9, body.format || "mp3", env);
      }
      return jsonResp({ error: "method_not_allowed" }, 405);
    }

    return jsonResp({ error: "not_found" }, 404);
  }
};
