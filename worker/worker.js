// SimonRadio 24/7 Audio Proxy (Cloudflare Workers, 0 dependencies)
// Endpoints:
//   GET /health
//   GET /search?q=<query>&src=audius|yt
//   GET /audius/<trackId>.mp3
//   GET /yt/<videoId>.m4a
//   GET /proxy/stream.mp3?url=<encoded>   (or /proxy/stream.m3u8?url=<encoded>)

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
  const s = (input || '').trim().replace(/\.(m4a|mp3|mp4)$/i, '');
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
      headers: { 'User-Agent': 'SimonRadio/1.1.2' }
    });
    if (!r.ok) return null;
    return await r.json();
  } catch (_) {
    return null;
  } finally {
    clearTimeout(t);
  }
}

async function searchArchive(q, httpOrigin) {
  const safeQ = q.replace(/["()\\]/g, ' ').trim();
  if (!safeQ) return [];
  const url = `https://archive.org/advancedsearch.php?q=${encodeURIComponent(`mediatype:audio AND (${safeQ})`)}&fl[]=identifier&fl[]=title&fl[]=creator&sort[]=downloads+desc&rows=20&output=json`;
  const data = await fetchJson(url, 8000);
  const docs = (data && data.response && Array.isArray(data.response.docs)) ? data.response.docs : [];
  return docs.map((d) => {
    const id = d.identifier;
    if (!id) return null;
    const title = Array.isArray(d.title) ? d.title[0] : (d.title || id);
    const creator = Array.isArray(d.creator) ? d.creator[0] : (d.creator || 'Archive');
    return {
      name: String(title).slice(0, 80),
      tag: `MP3 • ${String(creator).slice(0, 30)}`,
      url: `${httpOrigin}/archive/${encodeURIComponent(id)}.mp3`
    };
  }).filter(Boolean);
}

async function resolveArchiveMp3(id) {
  const meta = await fetchJson(`https://archive.org/metadata/${encodeURIComponent(id)}`, 8000);
  const files = (meta && Array.isArray(meta.files)) ? meta.files : [];
  const mp3s = files.filter((f) => f && typeof f.name === 'string' && /\.mp3$/i.test(f.name));
  if (mp3s.length === 0) return null;
  const pick = mp3s.find((f) => !/_64kb\.mp3$/i.test(f.name)) || mp3s[0];
  const encodedName = pick.name.split('/').map(encodeURIComponent).join('/');
  return `https://archive.org/download/${encodeURIComponent(id)}/${encodedName}`;
}

async function searchAudius(q, httpOrigin) {
  const data = await fetchJson(
    `https://api.audius.co/v1/tracks/search?query=${encodeURIComponent(q)}&app_name=simonradio`
  );
  const rows = (data && Array.isArray(data.data)) ? data.data : [];
  return rows.slice(0, 15).map((t) => ({
    name: t.title || 'Untitled',
    tag: `Audius • ${(t.user && t.user.name) ? t.user.name : 'MP3'}`,
    url: `${httpOrigin}/audius/${encodeURIComponent(t.id)}.mp3`
  }));
}

async function searchMusic(q, httpOrigin) {
  const [arch, aud] = await Promise.all([
    searchArchive(q, httpOrigin),
    searchAudius(q, httpOrigin)
  ]);
  return [...arch, ...aud];
}

async function searchYouTube(q, httpOrigin) {
  const directId = extractVideoId(q);
  if (directId) {
    return [{
      name: `YouTube (${directId})`,
      tag: 'YouTube Audio • Proxy',
      url: `${httpOrigin}/yt/${directId}.m4a`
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
          url: `${httpOrigin}/yt/${vid}.m4a`
        };
      }).filter(Boolean);
    }
  }
  return [];
}

async function proxyAudio(upstreamUrl, req, defaultMime = 'audio/mpeg', httpOrigin = '') {
  const headers = { 'User-Agent': 'SimonRadio/1.1.2' };
  const range = req.headers.get('Range');
  if (range) headers['Range'] = range;
  const r = await fetch(upstreamUrl, { headers, redirect: 'follow' });
  if (!r.ok && r.status !== 206) {
    return jsonResp({ error: 'upstream_failed', status: r.status }, 502);
  }
  const ct = r.headers.get('content-type') || defaultMime;

  // Rewrite HLS playlists so every nested playlist/segment also loads over HTTP for iOS 8.4
  if (httpOrigin && (/mpegurl/i.test(ct) || /\.m3u8(\?|$)/i.test(upstreamUrl))) {
    const text = await r.text();
    const base = r.url || upstreamUrl;
    const rewritten = text.split('\n').map((line) => {
      const trimmed = line.trim();
      if (!trimmed || trimmed.startsWith('#')) return line;
      try {
        const abs = new URL(trimmed, base).toString();
        const ext = /\.m3u8(\?|$)/i.test(abs) ? 'm3u8' : 'ts';
        return `${httpOrigin}/proxy/s.${ext}?url=${encodeURIComponent(abs)}`;
      } catch (_) {
        return line;
      }
    }).join('\n');
    return new Response(rewritten, {
      status: 200,
      headers: { 'Content-Type': 'application/vnd.apple.mpegurl', ...CORS }
    });
  }

  const outHeaders = new Headers(CORS);
  for (const k of ['content-type', 'content-length', 'content-range', 'accept-ranges']) {
    const v = r.headers.get(k);
    if (v) outHeaders.set(k, v);
  }
  if (!outHeaders.has('content-type')) outHeaders.set('content-type', defaultMime);
  return new Response(r.body, { status: r.status, headers: outHeaders });
}

async function resolveYouTubeAudio(videoId) {
  for (const base of PIPED_INSTANCES) {
    const data = await fetchJson(`${base}/streams/${encodeURIComponent(videoId)}`, 8000);
    const streams = (data && Array.isArray(data.audioStreams)) ? data.audioStreams : [];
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
    const httpOrigin = u.origin.replace(/^https:/, 'http:');

    if (path === '/' || path === '/health') {
      return jsonResp({ ok: true, service: 'simonradio-proxy', version: '1.1.3' });
    }

    if (path === '/search') {
      const q = (u.searchParams.get('q') || '').trim();
      const src = (u.searchParams.get('src') || 'audius').toLowerCase();
      if (!q) return jsonResp({ items: [] });
      const items = (src === 'yt') ? await searchYouTube(q, httpOrigin) : await searchMusic(q, httpOrigin);
      return jsonResp({ src, count: items.length, items });
    }

    if (path.startsWith('/archive/')) {
      const id = decodeURIComponent(path.slice('/archive/'.length).replace(/\.mp3$/i, ''));
      if (!id) return jsonResp({ error: 'invalid_id' }, 400);
      const mp3Url = await resolveArchiveMp3(id);
      if (!mp3Url) return jsonResp({ error: 'no_mp3_in_archive', id }, 404);
      return proxyAudio(mp3Url, request, 'audio/mpeg');
    }

    if (path.startsWith('/audius/')) {
      const id = path.slice('/audius/'.length).replace(/\.mp3$/i, '').replace(/[^A-Za-z0-9_-]/g, '');
      if (!id) return jsonResp({ error: 'invalid_id' }, 400);
      return proxyAudio(`https://api.audius.co/v1/tracks/${id}/stream?app_name=simonradio`, request, 'audio/mpeg');
    }

    if (path.startsWith('/yt/')) {
      const vid = extractVideoId(path.slice('/yt/'.length));
      if (!vid) return jsonResp({ error: 'invalid_video_id' }, 400);
      const audioUrl = await resolveYouTubeAudio(vid);
      if (!audioUrl) {
        return jsonResp({ error: 'yt_blocked_or_unavailable', videoId: vid }, 502);
      }
      return proxyAudio(audioUrl, request, 'audio/mp4');
    }

    if (path === '/proxy' || path.startsWith('/proxy/')) {
      const target = (u.searchParams.get('url') || '').trim();
      if (!/^https?:\/\//i.test(target)) return jsonResp({ error: 'invalid_url' }, 400);
      return proxyAudio(target, request, 'audio/mpeg', httpOrigin);
    }

    return jsonResp({ error: 'not_found' }, 404);
  }
};
