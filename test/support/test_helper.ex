defmodule TestHelper do
  def eventually(fun, opts \\ []) do
    eventually(fun, Keyword.get(opts, :attempts, 10), Keyword.get(opts, :delay, 100))
  end

  defp eventually(fun, attempts, delay) do
    fun.()
  rescue
    e in [ExUnit.AssertionError] ->
      if attempts == 1, do: reraise(e, __STACKTRACE__)
      Process.sleep(delay)
      eventually(fun, attempts - 1, delay)
  end

  # Drains all Home Assistant discovery config messages published by
  # MqttPublisherMock, so they don't leak into subsequent assertions.
  def drain_discovery_configs do
    receive do
      {MqttPublisherMock, {:publish, "homeassistant/" <> _, _, [retain: true, qos: 1]}} ->
        drain_discovery_configs()
    after
      200 -> :ok
    end
  end

  @doc """
  Decrypts an `aes128gcm` Web Push body, i.e. performs the user agent's half of
  RFC 8291. Written out independently of the implementation under test.
  """
  def decrypt_web_push(body, subscription_private_key, auth_secret) do
    <<salt::binary-size(16), _rs::unsigned-big-integer-size(32), id_length, rest::binary>> = body
    <<server_public_key::binary-size(id_length), payload::binary>> = rest

    {subscription_public_key, _private} =
      :crypto.generate_key(:ecdh, :prime256v1, subscription_private_key)

    shared_secret =
      :crypto.compute_key(:ecdh, server_public_key, subscription_private_key, :prime256v1)

    ikm =
      auth_secret
      |> hmac(shared_secret)
      |> hmac("WebPush: info\0" <> subscription_public_key <> server_public_key <> <<1>>)
      |> binary_part(0, 32)

    prk = hmac(salt, ikm)
    cek = hmac(prk, "Content-Encoding: aes128gcm\0" <> <<1>>) |> binary_part(0, 16)
    nonce = hmac(prk, "Content-Encoding: nonce\0" <> <<1>>) |> binary_part(0, 12)

    ciphertext_length = byte_size(payload) - 16
    <<ciphertext::binary-size(ciphertext_length), tag::binary-size(16)>> = payload

    :aes_128_gcm
    |> :crypto.crypto_one_time_aead(cek, nonce, ciphertext, "", tag, false)
    |> String.replace_suffix(<<2>>, "")
  end

  defp hmac(key, data), do: :crypto.mac(:hmac, :sha256, key, data)

  defmacro decimal(value) do
    value
    |> to_string()
    |> Decimal.new()
    |> Macro.escape()
  end
end
