// Service worker: makes the app open instantly from the phone's cache, with or without internet,
// so it can start measuring (and logging the errors) right away instead of showing an empty screen.
//
// BUILD is stamped by .github/workflows/dist.yml on every deploy (APP_VERSION + commit). Each commit
// therefore gets a new cache name, so nothing is bumped by hand: a new deploy changes this file,
// the browser installs the new worker, and it replaces the old cache.
const BUILD = '__BUILD__';
const CACHE = `kuki-${BUILD}`;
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
        // cache: 'reload' skips the browser's HTTP cache, so the new build is what gets stored.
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

// Only this site's own files are served from the cache. Everything else (checkip, the DNS lookups)
// is never touched here: those requests always go to the network, so the measurements stay real.
self.addEventListener('fetch', (event) => {
    const req = event.request;
    if (req.method !== 'GET' || new URL(req.url).origin !== self.location.origin) return;
    const url = new URL(req.url);
    // Any page of the app (with or without a query string) is the app itself.
    const key = req.mode === 'navigate' ? './' : url.pathname;
    event.respondWith((async () => {
        const cache = await caches.open(CACHE);
        const cached = await cache.match(key, { ignoreSearch: true });
        if (cached) return cached; // instant, even offline; updates arrive as a new build of this worker
        try {
            return await fetch(req);
        } catch (e) {
            return (await cache.match('./')) || Response.error();
        }
    })());
});
