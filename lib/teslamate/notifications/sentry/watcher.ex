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
  """

  use GenServer

  require Logger

  import Core.Dependency, only: [call: 3]

  alias TeslaMate.Log
  alias TeslaMate.Log.Car
  alias TeslaMate.Notifications
  alias TeslaMate.Notifications.Sentry.{FleetTelemetry, State}
  alias TeslaMate.Vehicles
  alias TeslaMate.Vehicles.Vehicle.Summary

  defstruct [:car_id, :deps, :source, :state, :name, :geofence]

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
       state: State.new(Keyword.take(opts, [:aware_cooldown, :panic_cooldown]))
     }}
  end

  @impl true
  def handle_info(%Summary{} = summary, %Data{} = data) do
    data = %Data{data | name: name(summary, data), geofence: summary.geofence}

    case data.source do
      :polling -> {:noreply, transition(summary |> State.from_summary(), data)}
      _other -> {:noreply, data}
    end
  end

  def handle_info({:sentry_mode, sentry_state}, %Data{source: :fleet_telemetry} = data) do
    {:noreply, transition(sentry_state, data)}
  end

  def handle_info(_message, %Data{} = data), do: {:noreply, data}

  defp transition(sentry_state, %Data{} = data) do
    previous = data.state.sentry_state

    case State.update(data.state, sentry_state) do
      {:notify, type, state} ->
        Logger.info("Sentry Mode: #{previous} -> #{sentry_state}", car_id: data.car_id)

        event = State.event(type, car_id: data.car_id, name: data.name, geofence: data.geofence)

        :ok = call(data.deps.notifications, :dispatch, [event])

        %Data{data | state: state}

      {:ignore, state} ->
        if previous != sentry_state do
          Logger.debug("Sentry Mode: #{previous} -> #{sentry_state}", car_id: data.car_id)
        end

        %Data{data | state: state}
    end
  end

  defp name(%Summary{display_name: name}, _data) when is_binary(name) and name != "", do: name
  defp name(%Summary{car: %Car{name: name}}, _data) when is_binary(name) and name != "", do: name
  defp name(%Summary{}, %Data{name: name}), do: name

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
