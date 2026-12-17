// Push notifications were intentionally retired from Pager.
// If an older browser still has this worker installed, unregister it.
self.addEventListener("install", () => {
  self.skipWaiting();
});

self.addEventListener("activate", (event) => {
  event.waitUntil(self.registration.unregister());
});
