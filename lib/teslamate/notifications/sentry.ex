defmodule TeslaMate.Notifications.Sentry do
  @moduledoc """
  Supervises the Sentry Mode notification producers: one
  `TeslaMate.Notifications.Sentry.Watcher` per vehicle, kept in step with the
  cars on record by `Watchers`, and – when a fleet-telemetry broker is
  configured – the MQTT ingestion that feeds them.

  Configuring a broker sets what the watchers *prefer*, not what they are
  limited to; see `TeslaMate.Notifications.Sentry.Watcher` for how a vehicle
  that does not stream is still watched.
  """

  use Supervisor

  require Logger

  alias __MODULE__.{FleetTelemetry, Watchers}

  @watcher_supervisor __MODULE__.WatcherSupervisor

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    telemetry = Keyword.get(opts, :fleet_telemetry, FleetTelemetry.config())
    source = if telemetry, do: :fleet_telemetry, else: :polling

    if source == :fleet_telemetry do
      Logger.info("Sentry Mode notifications will use Fleet Telemetry where a vehicle streams it")
    end

    supervisor = Keyword.get(opts, :watcher_supervisor, @watcher_supervisor)

    watchers =
      opts
      |> Keyword.take([:vehicles, :cars, :interval])
      |> Keyword.merge(supervisor: supervisor, source: source)

    children =
      [
        {DynamicSupervisor, name: supervisor, strategy: :one_for_one},
        {Watchers, watchers},
        if(telemetry, do: {FleetTelemetry, telemetry})
      ]
      |> Enum.reject(&is_nil/1)

    # `:rest_for_one` so that a restart of the supervisor the watchers run under
    # takes `Watchers` with it, which puts them back immediately rather than at
    # the next reconcile. A broker blip is left to itself: the watchers hold
    # their own subscriptions and have nothing to re-establish.
    Supervisor.init(children, strategy: :rest_for_one)
  end
end
