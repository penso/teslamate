// TeslaMate service worker.
//
// Deliberately limited to notifications: no fetch handler, no offline caching.
// Adding those would change how every request behaves, which is out of scope
// for push support.

self.addEventListener("install", () => {
  self.skipWaiting();
});

self.addEventListener("activate", (event) => {
  event.waitUntil(self.clients.claim());
});

self.addEventListener("push", (event) => {
  let payload = {};

  try {
    payload = event.data ? event.data.json() : {};
  } catch (_error) {
    payload = { body: event.data ? event.data.text() : "" };
  }

  const title = payload.title || "TeslaMate";
  const options = {
    body: payload.body || "",
    icon: "/android-chrome-192x192.png",
    badge: "/android-chrome-192x192.png",
    tag: payload.tag,
    timestamp: payload.timestamp ? Date.parse(payload.timestamp) : Date.now(),
    data: { url: payload.url || "/" },
  };

  event.waitUntil(self.registration.showNotification(title, options));
});

self.addEventListener("notificationclick", (event) => {
  event.notification.close();

  const url = (event.notification.data && event.notification.data.url) || "/";
  const target = new URL(url, self.location.origin).href;

  event.waitUntil(
    self.clients
      .matchAll({ type: "window", includeUncontrolled: true })
      .then((clientList) => {
        const client = clientList[0];

        if (client) {
          if ("navigate" in client) client.navigate(target);
          return client.focus();
        }

        return self.clients.openWindow(target);
      }),
  );
});
