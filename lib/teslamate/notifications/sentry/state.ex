defmodule TeslaMate.Notifications.Sentry.State do
  @moduledoc """
  Sentry Mode state, its transitions and the bookkeeping that keeps one
  incident from producing a burst of notifications.

  The vocabulary is Tesla's, as published by Fleet Telemetry:

      Unknown | Off | Idle | Armed | Aware | Panic | Quiet

  Two sources feed it. Fleet Telemetry reports `SentryModeState` verbatim. The
  polled Fleet API cannot: it only exposes `sentry_mode` and, while Sentry Mode
  records an event, `center_display_state == 7` – so it can distinguish
  `:off`, `:armed` and `:aware`, and never sees `:panic`.

  Keeping both on one vocabulary means the transition rules, the throttling and
  the notification wording live here once.
  """

  alias TeslaMate.Notifications.Event
  alias TeslaMate.Vehicles.Vehicle.Summary

  @recording_display_state 7

  @default_aware_cooldown :timer.minutes(5)
  @default_panic_cooldown :timer.seconds(10)

  @type sentry_state :: :unknown | :off | :idle | :armed | :aware | :panic | :quiet
  @type event_type :: :sentry_aware | :sentry_panic

  @type t :: %__MODULE__{
          sentry_state: sentry_state,
          notified_at: %{event_type => integer},
          aware_cooldown: non_neg_integer,
          panic_cooldown: non_neg_integer
        }

  defstruct sentry_state: :unknown,
            notified_at: %{},
            aware_cooldown: @default_aware_cooldown,
            panic_cooldown: @default_panic_cooldown

  @doc "Builds the initial state of a vehicle that has not reported yet."
  @spec new(keyword) :: t
  def new(opts \\ []) do
    config = Application.get_env(:teslamate, TeslaMate.Notifications.Sentry, [])

    %__MODULE__{
      aware_cooldown:
        Keyword.get(opts, :aware_cooldown) ||
          Keyword.get(config, :aware_cooldown_ms, @default_aware_cooldown),
      panic_cooldown:
        Keyword.get(opts, :panic_cooldown) ||
          Keyword.get(config, :panic_cooldown_ms, @default_panic_cooldown)
    }
  end

  @doc """
  Derives the state from a polled vehicle summary.

  `:unknown` covers both a vehicle that has not been polled yet and one whose
  firmware does not report Sentry Mode.
  """
  @spec from_summary(Summary.t()) :: sentry_state
  def from_summary(%Summary{sentry_mode: nil}), do: :unknown
  def from_summary(%Summary{sentry_mode: false}), do: :off

  def from_summary(%Summary{sentry_mode: true, center_display_state: @recording_display_state}),
    do: :aware

  def from_summary(%Summary{sentry_mode: true}), do: :armed

  @doc """
  Parses a Fleet Telemetry `SentryModeState`.

  Accepts both the prefixed form the protobuf enum serialises to
  (`"SentryModeStateAware"`, sent when the vehicle config has `prefer_typed`
  set) and the bare form (`"Aware"`).
  """
  @spec from_telemetry(term) :: {:ok, sentry_state} | :error
  def from_telemetry(value) when is_binary(value) do
    case value
         |> String.trim()
         |> String.downcase()
         |> String.replace_prefix("sentrymodestate", "") do
      "unknown" -> {:ok, :unknown}
      "off" -> {:ok, :off}
      "idle" -> {:ok, :idle}
      "armed" -> {:ok, :armed}
      "aware" -> {:ok, :aware}
      "panic" -> {:ok, :panic}
      "quiet" -> {:ok, :quiet}
      _other -> :error
    end
  end

  def from_telemetry(_value), do: :error

  @doc """
  Records the vehicle's new state and reports whether it warrants a
  notification.

  Only two transitions do:

    * `:armed -> :aware`, i.e. Sentry Mode noticed something, and
    * anything known `-> :panic`, i.e. the alarm went off.

  Coming from `:unknown` never notifies. That is what keeps a restart – or a
  retained MQTT message replayed on reconnect – from announcing an incident
  that is already over. Going *to* `:unknown` is not recorded at all, so a
  vehicle that stops reporting keeps the state it last had rather than losing
  the next transition to that same rule.
  """
  @spec update(t, sentry_state, integer) ::
          {:notify, event_type, t} | {:ignore, t}
  def update(state, next, now \\ monotonic_now())

  # `:unknown` is the absence of a reading rather than a state of its own: a
  # sleeping vehicle polls as `sentry_mode: nil`, and telemetry has an `Unknown`
  # of its own. Recording it would make the next real reading look like a first
  # sighting, which never notifies – swallowing the alarm it was leading up to.
  def update(%__MODULE__{} = state, :unknown, _now), do: {:ignore, state}

  def update(%__MODULE__{sentry_state: previous} = state, next, now) do
    state = %__MODULE__{state | sentry_state: next}

    case event_type(previous, next) do
      nil -> {:ignore, state}
      type -> maybe_notify(state, type, now)
    end
  end

  @doc false
  def monotonic_now, do: System.monotonic_time(:millisecond)

  defp event_type(:unknown, _next), do: nil
  defp event_type(:panic, :panic), do: nil
  defp event_type(_previous, :panic), do: :sentry_panic
  defp event_type(:armed, :aware), do: :sentry_aware
  defp event_type(_previous, _next), do: nil

  defp maybe_notify(%__MODULE__{} = state, type, now) do
    cooldown = cooldown(state, type)

    case Map.get(state.notified_at, type) do
      last when is_integer(last) and cooldown > 0 and now - last < cooldown ->
        {:ignore, state}

      _otherwise ->
        {:notify, type, %__MODULE__{state | notified_at: Map.put(state.notified_at, type, now)}}
    end
  end

  defp cooldown(%__MODULE__{aware_cooldown: cooldown}, :sentry_aware), do: cooldown
  defp cooldown(%__MODULE__{panic_cooldown: cooldown}, :sentry_panic), do: cooldown

  @doc """
  Builds the notification for an event type.

  `name` and `geofence` are best effort context taken from the vehicle summary;
  neither is required and neither is waited for.
  """
  @spec event(event_type, keyword) :: Event.t()
  def event(type, opts) do
    car_id = Keyword.get(opts, :car_id)
    name = Keyword.get(opts, :name)
    geofence = Keyword.get(opts, :geofence)

    Event.new(type,
      car_id: car_id,
      title: title(type),
      body: body(type, name, geofence),
      url: "/",
      urgency: :high,
      ttl: ttl(type),
      metadata: %{name: name, geofence: geofence}
    )
  end

  defp title(:sentry_aware), do: "Sentry Mode activity detected"
  defp title(:sentry_panic), do: "Tesla alarm triggered"

  # Activity is only interesting while it is fresh; an alarm still is later on.
  defp ttl(:sentry_aware), do: 900
  defp ttl(:sentry_panic), do: 3600

  defp body(:sentry_aware, name, geofence) do
    case {name || "Your Tesla", geofence} do
      {name, nil} -> "#{name} detected activity while parked."
      {name, geofence} -> "#{name} detected activity at #{geofence}."
    end
  end

  defp body(:sentry_panic, name, geofence) do
    case {name || "Your Tesla", geofence} do
      {name, nil} -> "Sentry Mode raised an alarm on #{name}."
      {name, geofence} -> "Sentry Mode raised an alarm on #{name} at #{geofence}."
    end
  end
end
