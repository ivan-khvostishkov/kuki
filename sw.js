// Service worker: makes the app open instantly from the phone's cache, with or without internet,
// so it can start measuring (and logging the errors) right away instead of showing an empty screen.
//
// APP_VERSION matches the one in kuki.nosocial.net.html and is bumped with every change. It names the
// cache, so a new version replaces the old cache, and only once the new one is complete and verified. Freshness does not depend on it, though: every time
// the app opens from the cache, its files are also fetched in the background, and when they changed,
// the cache is updated and the open page offers a reload.
const APP_VERSION = '1.52.0';
const CACHE = `kuki-${APP_VERSION}`;
const SHELL = [
    './',
    './index.html',
    './kuki.nosocial.net.html',
    './manifest.webmanifest',
    './icons/icon.svg',
    './icons/icon-180.png',
    './icons/icon-192.png',
    './icons/icon-512.png'
];

// Only a response that is verifiably the app's own file is ever cached. A captive portal (hotel or airport Wi-Fi
// login), a proxy error page or a half-loaded update also answers 200; cached, it would replace the app and the
// next start without internet would show a blank or foreign page. So: same origin, not redirected away, and the
// right content: the page carries its version marker (exactly this worker's version when installing), the
// manifest parses as JSON, icons are images. Returns a clean copy (no redirect flag, which Safari refuses for a
// page), or null.
async function verified(res, path, exactVersion) {
    try {
        if (!res || !res.ok || res.type !== 'basic' || new URL(res.url).origin !== self.location.origin) return null;
        const body = await res.clone().arrayBuffer();
        const type = res.headers.get('content-type') || '';
        if (/(\/|\.html)$/.test(path)) {
            const html = new TextDecoder().decode(body);
            const m = /const APP_VERSION = '([^']+)';/.exec(html);
            if (!m || (exactVersion && m[1] !== APP_VERSION)) return null;
        } else if (path.endsWith('.webmanifest')) {
            JSON.parse(new TextDecoder().decode(body));
        } else if (/\.(png|svg)$/.test(path) && !type.startsWith('image/')) return null;
        return new Response(body, { status: res.status, statusText: res.statusText, headers: res.headers });
    } catch (e) { return null; }
}

self.addEventListener('install', (event) => {
    event.waitUntil((async () => {
        // All files are fetched and checked first; only a complete, verified set is stored. If anything is
        // missing or wrong, the install fails and the version already installed stays, with its cache.
        // cache: 'reload' skips the browser's HTTP cache, so the current files are what gets stored.
        const files = await Promise.all(SHELL.map(async (u) => {
            const path = new URL(u, self.location).pathname;
            const ok = await verified(await fetch(new Request(u, { cache: 'reload' })), path, true);
            if (!ok) throw new Error(`not the app's file: ${u}`);
            return [u, ok];
        }));
        const cache = await caches.open(CACHE);
        for (const [u, res] of files) await cache.put(u, res);
        await self.skipWaiting();
    })());
});

self.addEventListener('activate', (event) => {
    event.waitUntil((async () => {
        // Old versions go only now: this version's cache was filled and verified during install.
        if (!(await caches.has(CACHE))) return;
        for (const key of await caches.keys()) if (key !== CACHE) await caches.delete(key);
        await self.clients.claim();
    })());
});

async function refresh(cache, key, cached) {
    try {
        const fresh = await verified(await fetch(new Request(key, { cache: 'reload' })), new URL(key, self.location).pathname, false);
        if (!fresh) return; // offline, a login page, an error: keep what is cached
        const [a, b] = await Promise.all([cached.arrayBuffer(), fresh.clone().arrayBuffer()]);
        const same = a.byteLength === b.byteLength && new Uint8Array(a).every((x, i) => x === new Uint8Array(b)[i]);
        if (same) return;
        await cache.put(key, fresh);
        for (const c of await self.clients.matchAll()) c.postMessage({ type: 'kuki-updated' });
    } catch (e) { /* offline: keep what is cached */ }
}

// Only this site's own files are served from the cache. Everything else (checkip, the DNS lookups)
// is never touched here: those requests always go to the network, so the measurements stay real.
self.addEventListener('fetch', (event) => {
    const req = event.request;
    if (req.method !== 'GET' || new URL(req.url).origin !== self.location.origin) return;
    // The app's page (with or without a query string) is the app itself. Other pages, like the
    // WebAssembly version under /wasm/, are left to the network.
    const path = new URL(req.url).pathname;
    const app = /\/(index\.html|kuki\.nosocial\.net\.html)?$/.test(path) && !path.startsWith('/wasm');
    if (req.mode === 'navigate' && !app) return;
    const key = req.mode === 'navigate' ? './' : path;
    event.respondWith((async () => {
        const cache = await caches.open(CACHE);
        const cached = await cache.match(key, { ignoreSearch: true });
        if (cached) {
            event.waitUntil(refresh(cache, key, cached.clone())); // instant from the cache, refreshed behind the scenes
            return cached;
        }
        try {
            return await fetch(req);
        } catch (e) {
            return (await cache.match('./')) || Response.error();
        }
    })());
});
