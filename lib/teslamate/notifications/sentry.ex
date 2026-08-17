defmodule TeslaMate.Notifications.Sentry do
  @moduledoc """
  Supervises the Sentry Mode notification producers: one `Watcher` per vehicle
  and, when a fleet-telemetry broker is configured, the MQTT ingestion that
  feeds them.

  Like `TeslaMate.Mqtt.PubSub`, the set of vehicles is resolved once at startup;
  the supervisor is restarted together with `TeslaMate.Vehicles` when cars are
  added or removed.
  """

  use Supervisor

  require Logger

  alias __MODULE__.{FleetTelemetry, Watcher}
  alias TeslaMate.Vehicles

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    telemetry = Keyword.get(opts, :fleet_telemetry, FleetTelemetry.config())
    source = if telemetry, do: :fleet_telemetry, else: :polling

    if source == :fleet_telemetry do
      Logger.info("Sentry Mode notifications will use Fleet Telemetry")
    end

    watchers =
      opts
      |> Keyword.get_lazy(:car_ids, &car_ids/0)
      |> Enum.map(&{Watcher, [car_id: &1, source: source]})

    children =
      case telemetry do
        nil -> watchers
        config -> [{FleetTelemetry, config} | watchers]
      end

    Supervisor.init(children, strategy: :one_for_one)
  end

  defp car_ids do
    Enum.map(Vehicles.list(), & &1.car.id)
  end
end
