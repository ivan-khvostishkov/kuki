// Service worker: makes the app open instantly from the phone's cache, with or without internet,
// so it can start measuring (and logging the errors) right away instead of showing an empty screen.
//
// APP_VERSION matches the one in kuki.nosocial.net.html and is bumped with every change. It names the
// cache, so a new version replaces the old cache. Freshness does not depend on it, though: every time
// the app opens from the cache, its files are also fetched in the background, and when they changed,
// the cache is updated and the open page offers a reload.
const APP_VERSION = '1.20.0';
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

self.addEventListener('install', (event) => {
    event.waitUntil((async () => {
        const cache = await caches.open(CACHE);
        // cache: 'reload' skips the browser's HTTP cache, so the current files are what gets stored.
        await cache.addAll(SHELL.map((u) => new Request(u, { cache: 'reload' })));
        await self.skipWaiting();
    })());
});

self.addEventListener('activate', (event) => {
    event.waitUntil((async () => {
        for (const key of await caches.keys()) if (key !== CACHE) await caches.delete(key);
        await self.clients.claim();
    })());
});

async function refresh(cache, key, cached) {
    try {
        const fresh = await fetch(new Request(key, { cache: 'reload' }));
        if (!fresh.ok) return;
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
