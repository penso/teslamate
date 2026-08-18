---
id: push_notifications
title: Push Notifications
sidebar_label: Push Notifications
---

TeslaMate can send Web Push notifications to browsers and to the installed
TeslaMate PWA, including iPhone and iPad. No native app, no Apple Developer
account and no third-party push service are involved: notifications go straight
from your TeslaMate instance to the push service of the browser you subscribed
with.

The first event type is **Sentry Mode activity**. The notification subsystem is
generic, so further event types can be added without touching the transport.

## Requirements

- TeslaMate must be reachable over **HTTPS**. Service Workers and the Push API
  only work in secure contexts. `http://localhost` works for local testing.
- On **iOS and iPadOS**, Web Push only works when the site has been added to the
  Home Screen and is opened from there. Safari tabs cannot receive push
  notifications. The settings page detects this and says so.

## Configuration

Generate a VAPID key pair once:

```bash
mix teslamate.web_push.gen_keys
```

Or, when running a release or the Docker image:

```bash
docker compose exec teslamate bin/teslamate eval 'TeslaMate.Release.gen_web_push_keys()'
```

Then set the printed values as environment variables:

```yml
services:
  teslamate:
    environment:
      - WEB_PUSH_VAPID_PUBLIC_KEY=BN...
      - WEB_PUSH_VAPID_PRIVATE_KEY=k1...
      - WEB_PUSH_VAPID_SUBJECT=mailto:you@example.com
```

:::caution
Store the key pair permanently and never regenerate it. The keys identify your
TeslaMate instance to the push services, and every browser subscription is bound
to them. A new pair invalidates every existing subscription: each device only
starts receiving notifications again once its settings page has been opened,
which is where TeslaMate notices the change and subscribes again.
:::

`WEB_PUSH_VAPID_SUBJECT` must be a `mailto:` or `https:` URI. Push services use
it to contact the operator if a sender misbehaves.

Push notifications stay disabled while the keys are unset; TeslaMate keeps
working as before.

## Enabling notifications on a device

1. Open TeslaMate over HTTPS.
2. On iPhone or iPad: tap **Share → Add to Home Screen**, then open TeslaMate
   from the Home Screen.
3. Go to **Settings → Push Notifications** and press **Enable notifications**.
4. Accept the browser's permission prompt.
5. Press **Send test notification** and confirm that it arrives, ideally with
   the device locked.

Repeat this on every device you want notifications on; TeslaMate delivers to all
of them.

To stop receiving notifications on a device, press **Disable notifications** in
the same place. Subscriptions that a push service reports as expired or removed
are deleted automatically, so uninstalling the PWA eventually cleans itself up.

## Sentry Mode notifications

TeslaMate can learn about Sentry Mode two ways, and picks the better one per
vehicle. A car uses Fleet Telemetry from the moment it actually streams its
state; until then, and again if it falls silent for half an hour, TeslaMate
watches it through the polled Fleet API instead. So configuring a broker never
takes a car out of watch, whether it is an older one in a mixed fleet or simply
one whose VIN TeslaMate does not know yet.

### Fleet Telemetry (recommended)

Tesla's [fleet-telemetry](https://github.com/teslamotors/fleet-telemetry) server
reports the real `SentryModeState` — `Unknown`, `Off`, `Idle`, `Armed`, `Aware`,
`Panic`, `Quiet` — on change. TeslaMate reads it through the server's MQTT
dispatcher, which publishes every signal to

```
<topic_base>/<VIN>/v/<FieldName>
```

with the JSON encoded value as payload. No protobuf decoding is involved, and a
dedicated MQTT connection is used, so this works whether or not TeslaMate's own
MQTT integration is enabled.

Configure the fleet-telemetry server with the MQTT dispatcher and subscribe the
vehicle to the `SentryMode` field:

```json
{
  "mqtt": {
    "broker": "mosquitto:1883",
    "client_id": "fleet-telemetry",
    "topic_base": "telemetry",
    "qos": 1
  },
  "records": { "V": ["mqtt"] }
}
```

Then point TeslaMate at the same broker:

```yml
services:
  teslamate:
    environment:
      - FLEET_TELEMETRY_MQTT_HOST=mosquitto
      - FLEET_TELEMETRY_MQTT_TOPIC_BASE=telemetry
```

TeslaMate subscribes to `<topic_base>/+/v/SentryMode` only, and matches messages
to cars by VIN. Both the prefixed value (`"SentryModeStateAware"`, sent when the
vehicle configuration has `prefer_typed` set) and the bare value (`"Aware"`) are
accepted.

With this source, notifications arrive within seconds of the transition and
`Panic` produces a distinct, higher priority alarm notification.

Note that setting this up is real work outside TeslaMate: fleet-telemetry needs
a publicly reachable HTTPS endpoint with a valid certificate, a Tesla partner
registration, and a `fleet_telemetry_config` pushed to each vehicle. See the
[fleet-telemetry README](https://github.com/teslamotors/fleet-telemetry).

### Polled fallback

For a vehicle that does not stream telemetry, TeslaMate uses what the Fleet API
returns on every poll: `sentry_mode` (armed or not) and `center_display_state`, which is
`7` while Sentry Mode records an event — the same signal TeslaMate already shows
as the "Sentry Mode recording" icon on the car page. That yields `off`, `armed`
and `aware`; `panic` is not observable, so no alarm notification exists on this
path.

Latency is bound by polling: while Sentry Mode is armed the vehicle is not
allowed to sleep and is polled every 30 seconds (60 with the streaming API), so
a notification arrives within roughly that window rather than instantly, and
very short events can fall between two polls.

### Transitions and throttling

Both sources share the same rules. A notification is sent when a vehicle goes

- from `Armed` to `Aware` — activity detected, or
- from any known state to `Panic` — the alarm went off.

Coming out of `Unknown` never notifies, which is what stops a restart, or a
retained MQTT message replayed on reconnect, from announcing an incident that is
already over.

Activity notifications are throttled to one per vehicle every five minutes so
that a single incident does not produce a burst. Alarms bypass that and are only
deduplicated over a few seconds. Both are configurable:

```elixir
config :teslamate, TeslaMate.Notifications.Sentry,
  aware_cooldown_ms: :timer.minutes(5),
  panic_cooldown_ms: :timer.seconds(10)
```

## Security

TeslaMate assumes it runs on a trusted network or behind an authenticating
reverse proxy. The endpoints that manage push subscriptions inherit exactly that
model: they are LiveView events on the settings page and are as reachable as the
rest of the UI. If your instance is exposed to the internet, put it behind
authentication as you would anyway.

- The private VAPID key is only ever used server side and is never rendered into
  a page. The public key is, by design.
- Subscription keys are stored in the `push_subscriptions` table and are redacted
  from logs and crash reports.
- Push payloads are encrypted end-to-end (RFC 8291), so the push service relays
  the notification without being able to read it.

## Troubleshooting

**The settings page says push notifications are not configured.**
`WEB_PUSH_VAPID_PUBLIC_KEY` or `WEB_PUSH_VAPID_PRIVATE_KEY` is missing or not a
valid base64url encoded P-256 key pair.

**The enable button does not appear on iPhone.**
The page is open in a Safari tab. Add TeslaMate to the Home Screen and open it
from there.

**Nothing happens when enabling notifications.**
Check that TeslaMate is served over HTTPS and that `/service-worker.js` is
reachable. The browser console logs registration failures.

**Test notifications work, Sentry notifications do not.**
Confirm Sentry Mode is actually armed and that the car page shows the "Sentry
Mode recording" icon during an event. If it never appears, the vehicle is not
reporting `center_display_state` and TeslaMate has nothing to react to. Setting
the log level to debug shows the observed state changes.

**Notifications stopped after a redeploy.**
The VAPID key pair changed, which invalidates every subscription taken with the
old one. Set the pair permanently, then open the settings page on each device:
TeslaMate notices the mismatch and subscribes again on the spot. Until a device
has been opened once, it receives nothing.
