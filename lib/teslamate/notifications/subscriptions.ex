defmodule TeslaMate.Notifications.Subscriptions do
  @moduledoc """
  Persistence for Web Push subscriptions.

  Kept separate from `TeslaMate.Notifications` so that transports can read
  subscriptions without depending on the dispatcher.
  """

  import Ecto.Query, warn: false

  alias TeslaMate.Notifications.Subscription
  alias TeslaMate.Repo

  @doc "Lists all subscriptions, enabled or not."
  @spec list :: [Subscription.t()]
  def list do
    Subscription |> order_by(asc: :id) |> Repo.all()
  end

  @doc "Lists the subscriptions that push messages should be delivered to."
  @spec list_enabled :: [Subscription.t()]
  def list_enabled do
    from(s in Subscription, where: s.enabled == true, order_by: [asc: s.id]) |> Repo.all()
  end

  @doc "Returns the number of subscriptions that push messages are delivered to."
  @spec count_enabled :: non_neg_integer()
  def count_enabled do
    from(s in Subscription, where: s.enabled == true) |> Repo.aggregate(:count)
  end

  @doc "Fetches a subscription by its endpoint."
  @spec get(String.t() | nil) :: Subscription.t() | nil
  def get(endpoint) when is_binary(endpoint) do
    Repo.get_by(Subscription, endpoint: endpoint)
  end

  def get(_endpoint), do: nil

  @doc """
  Stores a subscription, replacing the keys of an existing one with the same
  endpoint.

  Accepts the payload shape produced by `PushSubscription.toJSON()`, i.e.
  `%{"endpoint" => ..., "keys" => %{"p256dh" => ..., "auth" => ...}}`. Only
  known fields are read; anything else in `attrs` is ignored.

  `enabled` is only ever set when the subscription is first stored. Browsers
  re-send their subscription whenever the settings page is opened, so replacing
  it would undo `disable/1` behind whoever called it.
  """
  @spec create_or_update(map) :: {:ok, Subscription.t()} | {:error, Ecto.Changeset.t()}
  def create_or_update(attrs) when is_map(attrs) do
    %Subscription{}
    |> Subscription.changeset(normalize(attrs))
    |> Repo.insert(
      on_conflict: {:replace, [:p256dh, :auth, :user_agent, :updated_at]},
      conflict_target: :endpoint
    )
  end

  @doc "Removes a subscription. Unknown endpoints are a no-op."
  @spec delete(String.t() | nil) :: :ok
  def delete(endpoint) when is_binary(endpoint) do
    {_count, _} = from(s in Subscription, where: s.endpoint == ^endpoint) |> Repo.delete_all()
    :ok
  end

  def delete(_endpoint), do: :ok

  @doc "Keeps a subscription around but stops delivering to it."
  @spec disable(String.t() | nil) :: :ok
  def disable(endpoint) when is_binary(endpoint) do
    {_count, _} =
      from(s in Subscription, where: s.endpoint == ^endpoint)
      |> Repo.update_all(set: [enabled: false, updated_at: DateTime.utc_now()])

    :ok
  end

  def disable(_endpoint), do: :ok

  defp normalize(attrs) do
    attrs = stringify(attrs)
    keys = attrs |> Map.get("keys", %{}) |> stringify()

    %{
      "endpoint" => attrs["endpoint"],
      "p256dh" => keys["p256dh"] || attrs["p256dh"],
      "auth" => keys["auth"] || attrs["auth"],
      "user_agent" => attrs["user_agent"] || attrs["userAgent"],
      "enabled" => Map.get(attrs, "enabled", true)
    }
  end

  defp stringify(map) when is_map(map) do
    Map.new(map, fn
      {key, value} when is_atom(key) -> {Atom.to_string(key), value}
      {key, value} -> {key, value}
    end)
  end

  defp stringify(_other), do: %{}
end
