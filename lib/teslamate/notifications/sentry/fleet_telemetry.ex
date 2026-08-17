defmodule TeslaMate.Notifications.Sentry.FleetTelemetry do
  @moduledoc """
  Ingests `SentryModeState` from a self-hosted
  [fleet-telemetry](https://github.com/teslamotors/fleet-telemetry) server.

  The server's MQTT dispatcher publishes every signal as its own retained-or-not
  message on

      <topic_base>/<VIN>/v/<FieldName>

  with the JSON encoded value as payload, so `SentryMode` arrives as a plain
  JSON string – `"SentryModeStateAware"`, or `"Aware"` when the vehicle
  configuration does not set `prefer_typed`. Signals are sent on change, which
  is what makes the exact `Armed -> Aware` and `-> Panic` transitions available
  in the first place.

  Only that one field is subscribed to. Decoding protobuf is not necessary: the
  MQTT dispatcher already hands out JSON, and TeslaMate already speaks MQTT.

  A dedicated connection is used rather than the one `TeslaMate.Mqtt` publishes
  through, so that telemetry ingestion does not depend on TeslaMate's own MQTT
  integration being enabled or pointing at the same broker.
  """

  use Supervisor

  require Logger

  alias __MODULE__.Handler

  @default_topic_base "telemetry"

  @doc "The PubSub topic a vehicle's Sentry Mode states are broadcast on."
  @spec topic(String.t()) :: String.t()
  def topic(vin) when is_binary(vin), do: "#{__MODULE__}/#{vin}"

  @doc "Subscribes the calling process to a vehicle's Sentry Mode states."
  @spec subscribe(String.t()) :: :ok | {:error, term}
  def subscribe(vin) when is_binary(vin) do
    Phoenix.PubSub.subscribe(TeslaMate.PubSub, topic(vin))
  end

  @doc """
  Broadcasts a Sentry Mode state to whoever watches `vin`.
  """
  @spec broadcast(String.t(), TeslaMate.Notifications.Sentry.State.sentry_state()) :: :ok
  def broadcast(vin, sentry_state) do
    Phoenix.PubSub.broadcast(TeslaMate.PubSub, topic(vin), {:sentry_mode, sentry_state})
  end

  @doc "Whether a fleet-telemetry MQTT broker is configured."
  @spec configured? :: boolean
  def configured?, do: config() != nil

  @doc false
  def config, do: Application.get_env(:teslamate, :fleet_telemetry_mqtt)

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    topic_base = Keyword.get(opts, :topic_base) || @default_topic_base
    topic_filter = "#{topic_base}/+/v/SentryMode"

    Logger.info("Subscribing to Fleet Telemetry Sentry Mode on #{topic_filter}")

    children = [
      {Tortoise311.Connection, connection_config(opts, topic_filter)}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  alias Tortoise311.Transport

  defp connection_config(opts, topic_filter) do
    socket_opts = if opts[:ipv6], do: [:inet6], else: []

    server =
      if opts[:tls] do
        verify = if opts[:accept_invalid_certs], do: :verify_none, else: :verify_peer

        {Transport.SSL,
         host: opts[:host],
         port: opts[:port] || 8883,
         cacertfile: CAStore.file_path(),
         verify: verify,
         opts: socket_opts}
      else
        {Transport.Tcp, host: opts[:host], port: opts[:port] || 1883, opts: socket_opts}
      end

    [
      client_id: generate_client_id(),
      user_name: opts[:username],
      password: opts[:password],
      server: server,
      handler: {Handler, []},
      subscriptions: [{topic_filter, 1}]
    ]
  end

  defp generate_client_id do
    "TESLAMATE_FT_" <> (:rand.uniform() |> to_string() |> Base.encode16() |> String.slice(0..10))
  end
end
