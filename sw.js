// Lets the app open without a connection. It asks the network first, so a new version shows up on the next open.
// Only app files are kept here. The clinic's numbers stay in the page's own storage.
const NAME = 'clinic-scorecard-v1';
const FILES = ['./', 'manifest.webmanifest', 'icons/icon.svg', 'icons/icon-192.png', 'icons/icon-512.png', 'icons/apple-touch-icon.png', 'icons/favicon-32.png'];

self.addEventListener('install', e => {
  self.skipWaiting();
  e.waitUntil(caches.open(NAME).then(c => c.addAll(FILES.map(f => new Request(f, {cache: 'reload'})))));
});

// Other apps can share this web address, so only this app's old caches are removed.
self.addEventListener('activate', e => e.waitUntil(
  caches.keys().then(k => Promise.all(k.filter(n => n.startsWith('clinic-scorecard-') && n !== NAME).map(n => caches.delete(n)))).then(() => self.clients.claim())
));

self.addEventListener('fetch', e => {
  const r = e.request, u = new URL(r.url);
  if (r.method !== 'GET') return;
  const page = r.mode === 'navigate', font = /^fonts\.(googleapis|gstatic)\.com$/.test(u.host);
  if (!font && !u.href.startsWith(self.registration.scope)) return;
  const key = page ? './' : r;
  e.respondWith((async () => {
    const c = await caches.open(NAME), old = await c.match(key);
    if (font && old) return old;
    const net = fetch(page ? new Request(r.url, {cache: 'no-cache'}) : r).then(async n => {
      if (n.ok || n.type === 'opaque') await c.put(key, n.clone()).catch(() => {});
      return n;
    });
    if (!old) return net;
    // A saved copy exists, so don't leave someone waiting on a poor connection.
    net.catch(() => {});
    const slow = new Promise(ok => setTimeout(ok, 4000, old));
    return Promise.race([net.then(n => n.ok ? n : old, () => old), slow]);
  })());
});
