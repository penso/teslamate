defmodule TeslaMate.Notifications.WebPush do
  @moduledoc """
  Delivers notifications to browsers via the Web Push protocol.

  This module is the only place that knows about VAPID, message encryption and
  push service endpoints. It knows nothing about vehicles.
  """

  @behaviour TeslaMate.Notifications.Transport

  require Logger

  alias TeslaMate.Notifications.{Event, Subscription, Subscriptions}
  alias __MODULE__.{Client, Encryption, Vapid}

  # Push services keep the message for this long if the device is unreachable.
  @gone_statuses [404, 410]

  # Devices are delivered to concurrently: they sit behind different push
  # services, and one of them stalling until `Client.Finch`'s receive timeout
  # must not hold up an alarm to every device queued behind it.
  #
  # The timeout is a backstop above everything the client already bounds itself
  # by – waiting for the pool, connecting, and `Client.Finch`'s receive timeout –
  # so that it is the client that gives up on a stalled push service, and its
  # `410` handling still gets to retire the subscription.
  @max_concurrency 10
  @delivery_timeout :timer.seconds(60)

  @impl true
  def enabled?, do: Vapid.configured?()

  @impl true
  def deliver(%Event{} = event) do
    if enabled?() do
      Subscriptions.list_enabled()
      |> Task.async_stream(&deliver_to(&1, event),
        max_concurrency: @max_concurrency,
        ordered: false,
        timeout: @delivery_timeout,
        on_timeout: :kill_task
      )
      |> Stream.run()
    end

    :ok
  end

  @doc """
  Delivers an event to a single subscription.

  Subscriptions the push service reports as gone are removed.
  """
  @spec deliver_to(Subscription.t(), Event.t()) :: :ok | {:error, term()}
  def deliver_to(%Subscription{} = subscription, %Event{} = event) do
    with {:ok, keys} <- Subscription.keys(subscription),
         {:ok, body} <- encrypt(event, keys),
         {:ok, headers} <- headers(subscription.endpoint, event) do
      subscription
      |> post(body, headers, event)
      |> handle_response(subscription, event)
    else
      {:error, reason} = error ->
        Logger.warning(
          "Web Push: could not build message for #{describe(subscription)}: " <>
            inspect(reason),
          car_id: event.car_id
        )

        error
    end
  end

  @doc "The base64url encoded VAPID public key browsers subscribe with."
  @spec public_key :: String.t() | nil
  defdelegate public_key, to: Vapid

  defp encrypt(%Event{} = event, %{p256dh: p256dh, auth: auth}) do
    event
    |> Event.payload()
    |> Jason.encode!()
    |> Encryption.encrypt(p256dh, auth)
  end

  defp headers(endpoint, %Event{} = event) do
    with {:ok, authorization} <- Vapid.authorization(endpoint) do
      {:ok,
       [
         {"authorization", authorization},
         {"content-encoding", "aes128gcm"},
         {"content-type", "application/octet-stream"},
         {"ttl", Integer.to_string(event.ttl)},
         {"urgency", urgency(event.urgency)}
       ]}
    end
  end

  defp urgency(urgency) when urgency in [:very_low, :low, :normal, :high] do
    urgency |> Atom.to_string() |> String.replace("_", "-")
  end

  defp urgency(_urgency), do: "normal"

  defp post(%Subscription{endpoint: endpoint}, body, headers, _event) do
    Client.impl().post(endpoint, body, headers)
  end

  defp handle_response({:ok, status}, _subscription, _event) when status in 200..299 do
    :ok
  end

  defp handle_response({:ok, status}, subscription, event) when status in @gone_statuses do
    Logger.info(
      "Web Push: #{describe(subscription)} is gone (#{status}), removing the subscription",
      car_id: event.car_id
    )

    :ok = Subscriptions.delete(subscription.endpoint)
    {:error, :gone}
  end

  defp handle_response({:ok, status}, subscription, event) when status in [400, 401, 403] do
    Logger.error(
      "Web Push: #{describe(subscription)} rejected the request (#{status}). " <>
        "Check that WEB_PUSH_VAPID_SUBJECT and the VAPID key pair are valid.",
      car_id: event.car_id
    )

    {:error, {:rejected, status}}
  end

  defp handle_response({:ok, status}, subscription, event) do
    Logger.warning("Web Push: #{describe(subscription)} responded with #{status}",
      car_id: event.car_id
    )

    {:error, {:unexpected_status, status}}
  end

  defp handle_response({:error, reason}, subscription, event) do
    Logger.warning("Web Push: delivery to #{describe(subscription)} failed: #{inspect(reason)}",
      car_id: event.car_id
    )

    {:error, reason}
  end

  # Endpoints embed a device specific token, so only the push service is logged.
  defp describe(%Subscription{id: id, endpoint: endpoint}) do
    host = URI.parse(endpoint).host || "unknown"

    case id do
      nil -> "subscription (#{host})"
      id -> "subscription ##{id} (#{host})"
    end
  end
end
