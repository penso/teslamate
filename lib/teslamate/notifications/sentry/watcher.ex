defmodule TeslaMate.Notifications.Sentry.Watcher do
  @moduledoc """
  Turns one vehicle's Sentry Mode state changes into notification events.

  The watcher always subscribes to the vehicle's summary, which is where the
  name and the current geo-fence come from, and never touches the vehicle state
  machine itself.

  Where the Sentry *state* comes from depends on configuration:

    * `:fleet_telemetry` – `SentryModeState` as reported by a self-hosted
      [fleet-telemetry](https://github.com/teslamotors/fleet-telemetry) server,
      broadcast per VIN by `Sentry.FleetTelemetry`. Transitions are exact and
      arrive within seconds, and `Panic` is reported.

    * `:polling` – derived from the polled `sentry_mode` and
      `center_display_state`. While Sentry Mode is armed the vehicle is not
      allowed to sleep and is polled every 30 seconds (60 with the streaming
      API), so detection is bounded by that and short events can fall between
      two polls. `Panic` is not observable this way.

  Configuring a broker says where telemetry *may* come from, not that every
  vehicle streams it: a fleet can mix cars that do with cars that do not, and a
  car with no VIN on record cannot be subscribed to at all. So `:fleet_telemetry`
  is a preference rather than a switch – until a vehicle has actually streamed a
  state, and again once it has been silent for `telemetry_grace`, its polled
  state is used. Without that, the cars that do not stream would go quiet, which
  is the one failure a notification cannot report on its own.
  """

  use GenServer

  require Logger

  import Core.Dependency, only: [call: 3]

  alias TeslaMate.Locations.GeoFence
  alias TeslaMate.Log
  alias TeslaMate.Log.Car
  alias TeslaMate.Notifications
  alias TeslaMate.Notifications.Sentry.{FleetTelemetry, State}
  alias TeslaMate.Vehicles
  alias TeslaMate.Vehicles.Vehicle.Summary

  # How long a vehicle may stay silent on Fleet Telemetry before its polled
  # state is trusted again. Signals are only sent on change, so silence is the
  # normal state of a parked car; this is not about detecting an outage quickly
  # but about never leaving a vehicle unwatched indefinitely. Polling derives
  # the same `:armed` and `:aware`, so falling back does not itself notify.
  @default_telemetry_grace :timer.minutes(30)

  defstruct [:car_id, :deps, :source, :state, :name, :geofence, :telemetry_at, :telemetry_grace]

  alias __MODULE__, as: Data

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
    source = Keyword.get(opts, :source, :polling)

    deps = %{
      vehicles: Keyword.get(opts, :deps_vehicles, Vehicles),
      notifications: Keyword.get(opts, :deps_notifications, Notifications)
    }

    :ok = call(deps.vehicles, :subscribe_to_summary, [car_id])

    if source == :fleet_telemetry do
      subscribe_to_telemetry(car_id, Keyword.get(opts, :vin))
    end

    {:ok,
     %Data{
       car_id: car_id,
       deps: deps,
       source: source,
       telemetry_grace: Keyword.get(opts, :telemetry_grace, @default_telemetry_grace),
       state: State.new(Keyword.take(opts, [:aware_cooldown, :panic_cooldown]))
     }}
  end

  @impl true
  def handle_info(%Summary{} = summary, %Data{} = data) do
    data = %Data{data | name: name(summary, data), geofence: geofence(summary)}

    if polled?(data) do
      {:noreply, transition(State.from_summary(summary), data, :polling)}
    else
      {:noreply, data}
    end
  end

  def handle_info({:sentry_mode, sentry_state}, %Data{source: :fleet_telemetry} = data) do
    data = %Data{data | telemetry_at: State.monotonic_now()}
    {:noreply, transition(sentry_state, data, :fleet_telemetry)}
  end

  def handle_info(_message, %Data{} = data), do: {:noreply, data}

  # Whether the polled state is what this vehicle is currently watched through.
  defp polled?(%Data{source: :polling}), do: true
  defp polled?(%Data{telemetry_at: nil}), do: true

  defp polled?(%Data{telemetry_at: at, telemetry_grace: grace}) do
    State.monotonic_now() - at >= grace
  end

  defp transition(sentry_state, %Data{} = data, via) do
    previous = data.state.sentry_state

    case State.update(data.state, sentry_state) do
      {:notify, type, state} ->
        Logger.info("Sentry Mode: #{previous} -> #{sentry_state} (#{via})", car_id: data.car_id)

        event = State.event(type, car_id: data.car_id, name: data.name, geofence: data.geofence)

        :ok = call(data.deps.notifications, :dispatch, [event])

        %Data{data | state: state}

      # Logs what was recorded rather than what was read: a reading `State`
      # declines to record is not a change, and saying so would be a lie.
      {:ignore, %State{sentry_state: current} = state} ->
        if previous != current do
          Logger.debug("Sentry Mode: #{previous} -> #{current} (#{via})", car_id: data.car_id)
        end

        %Data{data | state: state}
    end
  end

  defp name(%Summary{display_name: name}, _data) when is_binary(name) and name != "", do: name
  defp name(%Summary{car: %Car{name: name}}, _data) when is_binary(name) and name != "", do: name
  defp name(%Summary{}, %Data{name: name}), do: name

  # A summary carries the whole geo-fence; an event only ever wants its name.
  # The struct has no `String.Chars` implementation to interpolate through, so
  # passing it on raises while building the notification – losing the very alarm
  # it was raised for, on every incident at a place the user has named.
  defp geofence(%Summary{geofence: %GeoFence{name: name}}), do: name
  defp geofence(%Summary{}), do: nil

  defp subscribe_to_telemetry(car_id, given_vin) do
    case given_vin || vin(car_id) do
      nil ->
        Logger.warning("No VIN on record, ignoring Sentry Mode telemetry", car_id: car_id)

      vin ->
        :ok = FleetTelemetry.subscribe(vin)
    end
  end

  defp vin(car_id) do
    case Log.get_car_by(id: car_id) do
      %Car{vin: vin} -> vin
      nil -> nil
    end
  end
end
