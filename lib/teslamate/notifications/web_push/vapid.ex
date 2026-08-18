defmodule TeslaMate.Notifications.WebPush.Vapid do
  @moduledoc """
  Voluntary Application Server Identification,
  [RFC 8292](https://www.rfc-editor.org/rfc/rfc8292).

  Signs a short lived ES256 JWT per push service origin and renders the
  `Authorization: vapid t=..., k=...` header from it.

  Keys are read from the application environment and must be stable across
  restarts – a new key pair invalidates every existing browser subscription.
  Generate a pair once with `mix teslamate.web_push.gen_keys`.
  """

  @curve :prime256v1
  @key_size 32

  # RFC 8292 allows at most 24 hours; stay well below it.
  @expiration 12 * 60 * 60

  @type keys :: %{public: binary, private: binary, subject: String.t()}

  @doc """
  Generates a P-256 key pair, base64url encoded and ready to be put into
  `WEB_PUSH_VAPID_PUBLIC_KEY` and `WEB_PUSH_VAPID_PRIVATE_KEY`.
  """
  @spec generate_keys :: %{public_key: String.t(), private_key: String.t()}
  def generate_keys do
    {public, private} = :crypto.generate_key(:ecdh, @curve)

    %{public_key: encode(public), private_key: encode(pad(private))}
  end

  @doc "Whether a usable key pair is configured."
  @spec configured? :: boolean()
  def configured?, do: match?({:ok, _keys}, keys())

  @doc "The base64url encoded public key, or `nil` if none is configured."
  @spec public_key :: String.t() | nil
  def public_key do
    case keys() do
      {:ok, %{public: public}} -> encode(public)
      {:error, _reason} -> nil
    end
  end

  @doc """
  Returns the configured and decoded key material.
  """
  @spec keys :: {:ok, keys} | {:error, :not_configured | :invalid_keys}
  def keys do
    config = Application.get_env(:teslamate, TeslaMate.Notifications.WebPush, [])

    with {:ok, public} <- fetch(config, :vapid_public_key),
         {:ok, private} <- fetch(config, :vapid_private_key),
         {:ok, public} <- decode_public(public),
         {:ok, private} <- decode_private(private) do
      subject = Keyword.get(config, :vapid_subject) || "mailto:teslamate@localhost"

      {:ok, %{public: public, private: private, subject: subject}}
    end
  end

  @doc """
  Builds the `Authorization` header value for a push service endpoint.
  """
  @spec authorization(String.t(), keyword) :: {:ok, String.t()} | {:error, term()}
  def authorization(endpoint, opts \\ []) do
    with {:ok, %{public: public} = keys} <- keys(),
         {:ok, audience} <- audience(endpoint),
         {:ok, jwt} <- sign(audience, keys, opts) do
      {:ok, "vapid t=#{jwt}, k=#{encode(public)}"}
    end
  end

  defp audience(endpoint) do
    case URI.parse(endpoint) do
      %URI{scheme: scheme, host: host, port: port} when is_binary(scheme) and is_binary(host) ->
        {:ok, URI.to_string(%URI{scheme: scheme, host: host, port: port})}

      _ ->
        {:error, :invalid_endpoint}
    end
  end

  defp sign(audience, %{private: private, subject: subject}, opts) do
    now = Keyword.get(opts, :now, System.system_time(:second))

    header = %{"typ" => "JWT", "alg" => "ES256"}
    claims = %{"aud" => audience, "exp" => now + @expiration, "sub" => subject}

    signing_input = encode(Jason.encode!(header)) <> "." <> encode(Jason.encode!(claims))
    der = :crypto.sign(:ecdsa, :sha256, signing_input, [private, @curve])

    with {:ok, signature} <- raw_signature(der) do
      {:ok, signing_input <> "." <> encode(signature)}
    end
  end

  # `:crypto.sign/4` returns a DER encoded ECDSA signature, JWS wants the raw
  # concatenation of R and S, each left padded to the curve's key size.
  defp raw_signature(<<0x30, _length, 0x02, rest::binary>>) do
    # Both lengths are bound within the pattern, immediately before the field
    # they size, so no value is carried in from an outer scope.
    case rest do
      <<r_length, r::binary-size(r_length), 0x02, s_length, s::binary-size(s_length)>> ->
        {:ok, pad(unsigned(r)) <> pad(unsigned(s))}

      _other ->
        {:error, :invalid_signature}
    end
  end

  defp raw_signature(_der), do: {:error, :invalid_signature}

  defp unsigned(<<0, rest::binary>>) when byte_size(rest) > 0, do: unsigned(rest)
  defp unsigned(bin), do: bin

  defp pad(bin) when byte_size(bin) >= @key_size, do: bin
  defp pad(bin), do: :binary.copy(<<0>>, @key_size - byte_size(bin)) <> bin

  defp fetch(config, key) do
    case Keyword.get(config, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, :not_configured}
    end
  end

  defp decode_public(value) do
    case decode(value) do
      {:ok, <<4, _::binary-size(64)>> = public} -> {:ok, public}
      _ -> {:error, :invalid_keys}
    end
  end

  defp decode_private(value) do
    case decode(value) do
      {:ok, private} when byte_size(private) <= @key_size -> {:ok, pad(private)}
      _ -> {:error, :invalid_keys}
    end
  end

  defp decode(value), do: value |> String.trim_trailing("=") |> Base.url_decode64(padding: false)

  defp encode(value), do: Base.url_encode64(value, padding: false)
end
