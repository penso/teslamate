defmodule TeslaMate.Notifications.Sentry.FleetTelemetry.Handler do
  @moduledoc """
  Decodes `SentryMode` messages published by a fleet-telemetry server and
  broadcasts them per VIN.
  """

  use Tortoise311.Handler

  require Logger

  alias TeslaMate.Notifications.Sentry.{FleetTelemetry, State}

  @impl true
  def init(_opts), do: {:ok, nil}

  @impl true
  def connection(:up, state) do
    Logger.info("Fleet Telemetry MQTT connection has been established")
    {:ok, state}
  end

  def connection(:down, state) do
    Logger.warning("Fleet Telemetry MQTT connection has been dropped")
    {:ok, state}
  end

  def connection(:terminating, state) do
    Logger.warning("Fleet Telemetry MQTT connection is terminating")
    {:ok, state}
  end

  @impl true
  def handle_message(topic, payload, state) do
    with {:ok, vin} <- vin(topic),
         {:ok, value} <- decode(payload),
         {:ok, sentry_state} <- State.from_telemetry(value) do
      :ok = FleetTelemetry.broadcast(vin, sentry_state)
    else
      :error ->
        Logger.warning("Ignoring unreadable Fleet Telemetry message on #{Enum.join(topic, "/")}")
    end

    {:ok, state}
  end

  @impl true
  def terminate(reason, _state) do
    Logger.warning("Fleet Telemetry MQTT client terminated: #{inspect(reason)}")
    :ok
  end

  # Topics are `<topic_base>/<VIN>/v/SentryMode` and the base may itself contain
  # slashes, so the VIN is counted from the end.
  defp vin(topic) do
    case Enum.split(topic, -3) do
      {_base, [vin, "v", _field]} when is_binary(vin) and vin != "" -> {:ok, vin}
      _other -> :error
    end
  end

  defp decode(payload) when is_binary(payload) do
    case Jason.decode(payload) do
      {:ok, value} when is_binary(value) -> {:ok, value}
      # Tolerate a broker or bridge that forwards the value unquoted.
      _other -> {:ok, payload}
    end
  end

  defp decode(_payload), do: :error
end
