// The app's shell, kept for when the Mac is out of reach: the page then says so instead of Safari's error. The API is
// never cached.
const SHELL = "crew-shell-3";
const FILES = ["/", "/app.js", "/lang.js", "/app.css", "/manifest.webmanifest", "/icon.png", "/icon-192.png", "/apple-touch-icon.png"];
self.addEventListener("install", (e) => { e.waitUntil(caches.open(SHELL).then((c) => c.addAll(FILES))); self.skipWaiting(); });
self.addEventListener("activate", (e) => {
  e.waitUntil(caches.keys().then((ks) => Promise.all(ks.filter((k) => k !== SHELL).map((k) => caches.delete(k)))));
  self.clients.claim();
});
self.addEventListener("fetch", (e) => {
  const url = new URL(e.request.url);
  if (url.pathname.startsWith("/api/") || e.request.method !== "GET") return;
  // The newest shell when the Mac answers, the kept one when it does not.
  e.respondWith(fetch(e.request).then((r) => {
    const copy = r.clone();
    caches.open(SHELL).then((c) => c.put(e.request, copy));
    return r;
  }).catch(() => caches.match(e.request)));
});

// A request pushed by the engine: shown at once (the phone requires it), its count on the icon. Tapping it opens the
// app on it; the answer is given there, with its context: no action button here.
self.addEventListener("push", (e) => {
  let m = {};
  try { m = e.data ? e.data.json() : {}; } catch { m = { title: "Crew", body: e.data && e.data.text() }; }
  e.waitUntil(Promise.all([
    self.registration.showNotification(m.title || "Crew", { body: m.body || (/^fr/i.test(self.navigator.language) ? "Une demande t'attend" : "A request is waiting"), tag: m.tag, icon: "/icon-192.png", badge: "/icon-192.png", data: { url: m.url || "/" } }),
    m.badge != null && self.navigator.setAppBadge ? self.navigator.setAppBadge(m.badge).catch(() => {}) : null,
  ]));
});

self.addEventListener("notificationclick", (e) => {
  e.notification.close();
  const url = (e.notification.data && e.notification.data.url) || "/";
  e.waitUntil(self.clients.matchAll({ type: "window", includeUncontrolled: true }).then((all) => {
    const open = all[0];
    if (open) { open.postMessage({ open: url }); return open.focus(); }
    return self.clients.openWindow(url);
  }));
});
