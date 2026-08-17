defmodule TeslaMate.Notifications.Sentry.Watcher do
  @moduledoc """
  Turns Sentry Mode state changes of a single vehicle into notification events.

  TeslaMate does not consume Tesla's Fleet Telemetry stream, so there is no
  `SentryModeState` enum to observe. What the Fleet API does report on every
  poll is

    * `sentry_mode` – whether Sentry Mode is armed, and
    * `center_display_state` – which is `7` while Sentry Mode records an event.

  Combining both yields the states below. The transition that matters is
  `:armed -> :recording`, the equivalent of Fleet Telemetry's `Armed -> Aware`.

  There is no equivalent of the `Panic` state in the polled data, so no
  alarm-level event is emitted; inventing one from `center_display_state` alone
  would be guesswork.

  Note that detection is bounded by the polling interval: while Sentry Mode is
  armed the vehicle is not allowed to sleep and is polled every 30 seconds (60
  with the streaming API), so a notification arrives within roughly that window
  and very short events may fall between two polls.
  """

  use GenServer

  require Logger

  import Core.Dependency, only: [call: 3]

  alias TeslaMate.Log.Car
  alias TeslaMate.Notifications
  alias TeslaMate.Notifications.Event
  alias TeslaMate.Vehicles
  alias TeslaMate.Vehicles.Vehicle.Summary

  @recording_display_state 7
  @default_cooldown :timer.minutes(5)

  defstruct [:car_id, :deps, :cooldown, :sentry_state, :last_notification]

  alias __MODULE__, as: State

  @type sentry_state :: :unknown | :off | :armed | :recording

  def child_spec(arg) do
    %{
      id: :"#{__MODULE__}#{Keyword.fetch!(arg, :car_id)}",
      start: {__MODULE__, :start_link, [arg]}
    }
  end

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))
  end

  @impl true
  def init(opts) do
    car_id = Keyword.fetch!(opts, :car_id)

    deps = %{
      vehicles: Keyword.get(opts, :deps_vehicles, Vehicles),
      notifications: Keyword.get(opts, :deps_notifications, Notifications)
    }

    :ok = call(deps.vehicles, :subscribe_to_summary, [car_id])

    {:ok,
     %State{
       car_id: car_id,
       deps: deps,
       cooldown: Keyword.get(opts, :cooldown, cooldown()),
       sentry_state: :unknown
     }}
  end

  @impl true
  def handle_info(%Summary{} = summary, %State{} = state) do
    {:noreply, handle_summary(summary, state)}
  end

  def handle_info(_message, %State{} = state), do: {:noreply, state}

  defp handle_summary(%Summary{} = summary, %State{sentry_state: previous} = state) do
    current = sentry_state(summary)

    if current != previous do
      Logger.debug("Sentry Mode: #{previous} -> #{current}", car_id: state.car_id)
    end

    state = %State{state | sentry_state: current}

    case {previous, current} do
      {:armed, :recording} -> notify(summary, state)
      {_previous, _current} -> state
    end
  end

  # `:unknown` covers both a vehicle that has not been polled yet and one whose
  # firmware does not report Sentry Mode. Starting up while a recording is
  # already in progress must not produce a notification.
  @spec sentry_state(Summary.t()) :: sentry_state
  defp sentry_state(%Summary{sentry_mode: nil}), do: :unknown
  defp sentry_state(%Summary{sentry_mode: false}), do: :off

  defp sentry_state(%Summary{sentry_mode: true, center_display_state: @recording_display_state}),
    do: :recording

  defp sentry_state(%Summary{sentry_mode: true}), do: :armed

  defp notify(%Summary{} = summary, %State{} = state) do
    now = System.monotonic_time(:millisecond)

    if throttled?(state, now) do
      Logger.debug("Sentry Mode: activity notification throttled", car_id: state.car_id)
      state
    else
      event =
        Event.new(:sentry_activity,
          car_id: state.car_id,
          title: "Sentry Mode activity detected",
          body: body(summary),
          url: "/",
          urgency: :high,
          ttl: 900,
          metadata: %{name: name(summary), geofence: summary.geofence}
        )

      :ok = call(state.deps.notifications, :dispatch, [event])

      %State{state | last_notification: now}
    end
  end

  defp throttled?(%State{last_notification: nil}, _now), do: false
  defp throttled?(%State{cooldown: cooldown}, _now) when cooldown <= 0, do: false

  defp throttled?(%State{last_notification: last, cooldown: cooldown}, now),
    do: now - last < cooldown

  defp body(%Summary{} = summary) do
    case {name(summary), summary.geofence} do
      {nil, nil} -> "Your Tesla detected activity while parked."
      {nil, geofence} -> "Your Tesla detected activity at #{geofence}."
      {name, nil} -> "#{name} detected activity while parked."
      {name, geofence} -> "#{name} detected activity at #{geofence}."
    end
  end

  defp name(%Summary{display_name: name}) when is_binary(name) and name != "", do: name
  defp name(%Summary{car: %Car{name: name}}) when is_binary(name) and name != "", do: name
  defp name(%Summary{}), do: nil

  defp cooldown do
    :teslamate
    |> Application.get_env(TeslaMate.Notifications, [])
    |> Keyword.get(:sentry_cooldown_ms, @default_cooldown)
  end
end
