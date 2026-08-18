defmodule TeslaMate.Notifications do
  @moduledoc """
  The Notifications context.

  TeslaMate produces `Event`s, the `Dispatcher` hands them to every configured
  `Transport`. Web Push is the only transport today, but nothing in the domain
  depends on it.
  """

  alias __MODULE__.{Dispatcher, Event, Subscription, Subscriptions, WebPush}

  @doc """
  Delivers an event through every enabled transport.
  """
  @spec dispatch(Event.t(), keyword) :: :ok
  defdelegate dispatch(event, opts \\ []), to: Dispatcher

  @doc "Whether at least one transport is able to deliver notifications."
  @spec enabled? :: boolean()
  def enabled?, do: Enum.any?(Dispatcher.transports(), & &1.enabled?())

  @doc "Delivers an event to a single Web Push subscription."
  @spec deliver_to(String.t(), Event.t()) :: :ok | {:error, term()}
  def deliver_to(endpoint, %Event{} = event) do
    case Subscriptions.get(endpoint) do
      nil -> {:error, :not_found}
      %Subscription{} = subscription -> WebPush.deliver_to(subscription, event)
    end
  end

  @doc "The VAPID public key browsers need in order to subscribe."
  @spec vapid_public_key :: String.t() | nil
  defdelegate vapid_public_key, to: WebPush, as: :public_key

  defdelegate list_subscriptions, to: Subscriptions, as: :list
  defdelegate list_enabled_subscriptions, to: Subscriptions, as: :list_enabled
  defdelegate count_enabled_subscriptions, to: Subscriptions, as: :count_enabled
  defdelegate get_subscription(endpoint), to: Subscriptions, as: :get
  defdelegate create_or_update_subscription(attrs), to: Subscriptions, as: :create_or_update
  defdelegate delete_subscription(endpoint), to: Subscriptions, as: :delete
  defdelegate disable_subscription(endpoint), to: Subscriptions, as: :disable
end
