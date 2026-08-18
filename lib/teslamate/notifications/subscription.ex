defmodule TeslaMate.Notifications.Subscription do
  @moduledoc """
  A Web Push subscription as handed out by a browser's `PushManager`.

  The `p256dh` and `auth` fields are the subscription's encryption keys. Anyone
  holding them together with the endpoint can deliver push messages to the
  device, so they are `redact`ed: Ecto derives an `Inspect` implementation that
  keeps them out of logs and crash reports.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @endpoint_max_length 2000
  @p256dh_byte_size 65
  @auth_byte_size 16

  schema "push_subscriptions" do
    field :endpoint, :string
    field :p256dh, :string, redact: true
    field :auth, :string, redact: true
    field :user_agent, :string
    field :enabled, :boolean, default: true

    timestamps(type: :utc_datetime_usec)
  end

  @doc false
  def changeset(subscription, attrs) do
    subscription
    |> cast(attrs, [:endpoint, :p256dh, :auth, :user_agent, :enabled])
    |> validate_required([:endpoint, :p256dh, :auth])
    |> validate_length(:endpoint, max: @endpoint_max_length)
    |> validate_endpoint()
    |> validate_key(:p256dh, @p256dh_byte_size)
    |> validate_key(:auth, @auth_byte_size)
    |> truncate(:user_agent, 255)
    |> unique_constraint(:endpoint)
  end

  @doc """
  Returns the raw (base64url decoded) subscription keys.
  """
  @spec keys(t) :: {:ok, %{p256dh: binary, auth: binary}} | {:error, :invalid_keys}
  def keys(%__MODULE__{p256dh: p256dh, auth: auth}) do
    with {:ok, p256dh} <- decode(p256dh),
         {:ok, auth} <- decode(auth),
         <<4, _::binary-size(64)>> <- p256dh,
         @auth_byte_size <- byte_size(auth) do
      {:ok, %{p256dh: p256dh, auth: auth}}
    else
      _ -> {:error, :invalid_keys}
    end
  end

  @doc """
  Decodes a base64url encoded value, tolerating both padded and unpadded input.
  """
  @spec decode(String.t() | nil) :: {:ok, binary} | :error
  def decode(value) when is_binary(value) do
    value |> String.trim_trailing("=") |> Base.url_decode64(padding: false)
  end

  def decode(_value), do: :error

  defp validate_endpoint(changeset) do
    validate_change(changeset, :endpoint, fn :endpoint, endpoint ->
      case URI.parse(endpoint) do
        %URI{scheme: "https", host: host} when is_binary(host) and host != "" -> []
        _ -> [endpoint: "must be a valid https URL"]
      end
    end)
  end

  defp validate_key(changeset, field, expected_size) do
    validate_change(changeset, field, fn ^field, value ->
      case decode(value) do
        {:ok, decoded} when byte_size(decoded) == expected_size -> []
        _ -> [{field, "must be #{expected_size} base64url encoded bytes"}]
      end
    end)
  end

  # Cuts on a codepoint boundary. The length is a sanity cap rather than a
  # column limit, but splitting a multi-byte character mid-way would leave
  # invalid UTF-8 – which `cast` has already waved through, and which Postgres
  # then rejects by raising rather than by failing the changeset.
  defp truncate(changeset, field, max) do
    case get_change(changeset, field) do
      value when is_binary(value) and byte_size(value) > max ->
        put_change(changeset, field, String.slice(value, 0, max))

      _ ->
        changeset
    end
  end
end
