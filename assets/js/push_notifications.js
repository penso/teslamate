// Browser side of Web Push support.
//
// The states below mirror what the settings page renders. `requestPermission`
// must be called synchronously from a user gesture – Safari on iOS rejects it
// otherwise – so the enable button is handled here rather than through a
// LiveView round trip.

export const UNSUPPORTED = "unsupported";
export const REQUIRES_HOME_SCREEN_INSTALL = "requires_home_screen_install";
export const PERMISSION_NOT_REQUESTED = "permission_not_requested";
export const PERMISSION_DENIED = "permission_denied";
export const SUBSCRIBED = "subscribed";
export const UNSUBSCRIBED = "unsubscribed";
export const ERROR = "error";

const SERVICE_WORKER_PATH = "/service-worker.js";

export function isSupported() {
  return (
    "serviceWorker" in navigator &&
    "PushManager" in window &&
    "Notification" in window
  );
}

// iPadOS reports itself as a Mac, hence the touch point check.
export function isIos() {
  const ua = navigator.userAgent || "";

  return (
    /iPad|iPhone|iPod/.test(ua) ||
    (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1)
  );
}

export function isStandalone() {
  return (
    window.navigator.standalone === true ||
    window.matchMedia("(display-mode: standalone)").matches
  );
}

export function urlBase64ToUint8Array(base64String) {
  const padding = "=".repeat((4 - (base64String.length % 4)) % 4);
  const base64 = (base64String + padding).replace(/-/g, "+").replace(/_/g, "/");
  const raw = window.atob(base64);
  const output = new Uint8Array(raw.length);

  for (let i = 0; i < raw.length; i++) output[i] = raw.charCodeAt(i);

  return output;
}

export function registerServiceWorker(path = SERVICE_WORKER_PATH) {
  if (!("serviceWorker" in navigator)) return Promise.resolve(null);

  return navigator.serviceWorker.register(path).catch((error) => {
    console.error("[push] service worker registration failed", error);
    return null;
  });
}

export const PushNotifications = {
  mounted() {
    this.el.addEventListener("click", (event) => {
      const action = event.target.closest("[data-push-action]");

      if (!action) return;

      event.preventDefault();

      switch (action.dataset.pushAction) {
        case "enable":
          // Kept in the gesture's call stack on purpose.
          this.enable();
          break;
        case "disable":
          this.disable();
          break;
        case "test":
          this.test();
          break;
      }
    });

    this.refresh();
  },

  vapidPublicKey() {
    return this.el.dataset.vapidPublicKey;
  },

  serviceWorkerPath() {
    return this.el.dataset.serviceWorkerPath || SERVICE_WORKER_PATH;
  },

  store(subscription) {
    const { endpoint, keys } = subscription.toJSON();

    this.pushEvent("push:subscribe", {
      endpoint,
      keys,
      user_agent: navigator.userAgent,
    });
  },

  report(state, endpoint = null) {
    this.state = state;
    this.endpoint = endpoint;
    this.pushEvent("push:state", { state, endpoint });
  },

  async refresh() {
    if (!isSupported()) {
      return this.report(
        isIos() && !isStandalone() ? REQUIRES_HOME_SCREEN_INSTALL : UNSUPPORTED,
      );
    }

    if (Notification.permission === "denied") {
      return this.report(PERMISSION_DENIED);
    }

    try {
      const registration = await registerServiceWorker(
        this.serviceWorkerPath(),
      );

      if (!registration) return this.report(ERROR);

      const subscription = await registration.pushManager.getSubscription();

      if (subscription) {
        // Re-send it: the browser keeps subscriptions across server restarts
        // and database resets, so this is what keeps both sides in sync.
        this.store(subscription);
        return this.report(SUBSCRIBED, subscription.endpoint);
      }

      return this.report(
        Notification.permission === "granted"
          ? UNSUBSCRIBED
          : PERMISSION_NOT_REQUESTED,
      );
    } catch (error) {
      console.error("[push] could not determine subscription state", error);
      this.report(ERROR);
    }
  },

  async enable() {
    const key = this.vapidPublicKey();

    if (!key) return this.report(ERROR);

    try {
      const permission = await Notification.requestPermission();

      if (permission !== "granted") {
        return this.report(
          permission === "denied"
            ? PERMISSION_DENIED
            : PERMISSION_NOT_REQUESTED,
        );
      }

      const registration = await navigator.serviceWorker.register(
        this.serviceWorkerPath(),
      );
      await navigator.serviceWorker.ready;

      const subscription =
        (await registration.pushManager.getSubscription()) ||
        (await registration.pushManager.subscribe({
          userVisibleOnly: true,
          applicationServerKey: urlBase64ToUint8Array(key),
        }));

      this.store(subscription);
      this.report(SUBSCRIBED, subscription.endpoint);
    } catch (error) {
      console.error("[push] could not subscribe", error);
      this.report(ERROR);
    }
  },

  async disable() {
    try {
      const registration = await navigator.serviceWorker.getRegistration(
        this.serviceWorkerPath(),
      );
      const subscription = registration
        ? await registration.pushManager.getSubscription()
        : null;

      if (subscription) {
        const { endpoint } = subscription;
        await subscription.unsubscribe();
        this.pushEvent("push:unsubscribe", { endpoint });
      }

      this.report(UNSUBSCRIBED);
    } catch (error) {
      console.error("[push] could not unsubscribe", error);
      this.report(ERROR);
    }
  },

  test() {
    if (this.endpoint) this.pushEvent("push:test", { endpoint: this.endpoint });
  },
};
