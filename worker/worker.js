// SimonRadio 24/7 Audio Proxy (Cloudflare Workers, 0 dependencies)
// Endpoints:
//   GET /health
//   GET /search?q=<query>&src=audius|yt
//   GET /audius/<trackId>
//   GET /yt/<videoId>

const PIPED_INSTANCES = [
  'https://api.piped.private.coffee',
  'https://pipedapi.kavin.rocks',
  'https://pipedapi.adminforge.de',
  'https://pipedapi.leptons.xyz'
];

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET,HEAD,OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type,Range'
};

function jsonResp(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: { 'Content-Type': 'application/json; charset=utf-8', ...CORS }
  });
}

function extractVideoId(input) {
  const s = (input || '').trim();
  const m = s.match(/(?:v=|youtu\.be\/|shorts\/|embed\/)([A-Za-z0-9_-]{11})/);
  if (m) return m[1];
  if (/^[A-Za-z0-9_-]{11}$/.test(s)) return s;
  return null;
}

async function fetchJson(url, timeoutMs = 7000) {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    const r = await fetch(url, {
      signal: ctrl.signal,
      headers: { 'User-Agent': 'SimonRadio/1.1' }
    });
    if (!r.ok) return null;
    return await r.json();
  } catch (_) {
    return null;
  } finally {
    clearTimeout(t);
  }
}

async function searchAudius(q, origin) {
  const data = await fetchJson(
    `https://api.audius.co/v1/tracks/search?query=${encodeURIComponent(q)}&app_name=simonradio`
  );
  const rows = (data && Array.isArray(data.data)) ? data.data : [];
  return rows.slice(0, 30).map((t) => ({
    name: t.title || 'Untitled',
    tag: `Audius • ${(t.user && t.user.name) ? t.user.name : 'MP3'}`,
    url: `${origin}/audius/${encodeURIComponent(t.id)}`
  }));
}

async function searchYouTube(q, origin) {
  const directId = extractVideoId(q);
  if (directId) {
    return [{
      name: `YouTube (${directId})`,
      tag: 'YouTube Audio • Proxy',
      url: `${origin}/yt/${directId}`
    }];
  }
  for (const base of PIPED_INSTANCES) {
    const data = await fetchJson(`${base}/search?q=${encodeURIComponent(q)}&filter=music_songs`);
    const items = (data && Array.isArray(data.items)) ? data.items : [];
    if (items.length > 0) {
      return items.slice(0, 25).map((it) => {
        const vid = extractVideoId(it.url || '');
        if (!vid) return null;
        return {
          name: it.title || vid,
          tag: `YouTube • ${it.uploaderName || 'Audio'}`,
          url: `${origin}/yt/${vid}`
        };
      }).filter(Boolean);
    }
  }
  return [];
}

async function proxyAudio(upstreamUrl, req) {
  const headers = { 'User-Agent': 'SimonRadio/1.1' };
  const range = req.headers.get('Range');
  if (range) headers['Range'] = range;
  const r = await fetch(upstreamUrl, { headers, redirect: 'follow' });
  if (!r.ok && r.status !== 206) {
    return jsonResp({ error: 'upstream_failed', status: r.status }, 502);
  }
  const outHeaders = new Headers(CORS);
  for (const k of ['content-type', 'content-length', 'content-range', 'accept-ranges']) {
    const v = r.headers.get(k);
    if (v) outHeaders.set(k, v);
  }
  if (!outHeaders.has('content-type')) outHeaders.set('content-type', 'audio/mpeg');
  return new Response(r.body, { status: r.status, headers: outHeaders });
}

async function resolveYouTubeAudio(videoId) {
  for (const base of PIPED_INSTANCES) {
    const data = await fetchJson(`${base}/streams/${encodeURIComponent(videoId)}`, 8000);
    const streams = (data && Array.isArray(data.audioStreams)) ? data.audioStreams : [];
    // Prefer M4A/MP4 audio for iOS 8.4 AVPlayer native compatibility
    const m4a = streams.find((s) => s.url && /mp4|m4a|aac/i.test(s.mimeType || ''));
    const pick = m4a || streams.find((s) => s.url);
    if (pick && pick.url) return pick.url;
  }
  return null;
}

export default {
  async fetch(request) {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
    const u = new URL(request.url);
    const path = u.pathname;

    if (path === '/' || path === '/health') {
      return jsonResp({ ok: true, service: 'simonradio-proxy', version: '1.1.0' });
    }

    if (path === '/search') {
      const q = (u.searchParams.get('q') || '').trim();
      const src = (u.searchParams.get('src') || 'audius').toLowerCase();
      if (!q) return jsonResp({ items: [] });
      const items = (src === 'yt') ? await searchYouTube(q, u.origin) : await searchAudius(q, u.origin);
      return jsonResp({ src, count: items.length, items });
    }

    if (path.startsWith('/audius/')) {
      const id = path.slice('/audius/'.length).replace(/[^A-Za-z0-9_-]/g, '');
      if (!id) return jsonResp({ error: 'invalid_id' }, 400);
      return proxyAudio(`https://api.audius.co/v1/tracks/${id}/stream?app_name=simonradio`, request);
    }

    if (path.startsWith('/yt/')) {
      const vid = extractVideoId(path.slice('/yt/'.length));
      if (!vid) return jsonResp({ error: 'invalid_video_id' }, 400);
      const audioUrl = await resolveYouTubeAudio(vid);
      if (!audioUrl) {
        return jsonResp({ error: 'yt_blocked_or_unavailable', videoId: vid }, 502);
      }
      return proxyAudio(audioUrl, request);
    }

    return jsonResp({ error: 'not_found' }, 404);
  }
};
