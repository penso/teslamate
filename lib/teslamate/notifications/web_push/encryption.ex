defmodule TeslaMate.Notifications.WebPush.Encryption do
  @moduledoc """
  Message Encryption for Web Push, [RFC 8291](https://www.rfc-editor.org/rfc/rfc8291).

  Produces a single `aes128gcm` record as defined by
  [RFC 8188](https://www.rfc-editor.org/rfc/rfc8188): the body is

      salt(16) || record_size(4) || key_id_length(1) || app_server_public_key(65) || ciphertext

  Only `:crypto` is used, so no additional dependency is pulled in. The
  implementation is verified against the test vector in RFC 8291, section 5.
  """

  @curve :prime256v1
  @key_info "WebPush: info\0"
  @cek_info "Content-Encoding: aes128gcm\0"
  @nonce_info "Content-Encoding: nonce\0"

  @salt_length 16
  @cek_length 16
  @nonce_length 12
  @tag_length 16
  @record_size 4096

  # A record holds the plaintext, the padding delimiter and the auth tag.
  @max_plaintext_size @record_size - 1 - @tag_length

  @type opts :: [salt: binary, keypair: {binary, binary}]

  @doc """
  Encrypts `plaintext` for a subscription's `p256dh` key and `auth` secret.

  Both keys are expected in their raw (decoded) form. `opts` may pin the `salt`
  and the ephemeral `keypair`, which is only used for testing against known
  vectors.
  """
  @spec encrypt(binary, binary, binary, opts) ::
          {:ok, binary} | {:error, :payload_too_large | :invalid_keys}
  def encrypt(plaintext, p256dh, auth, opts \\ [])

  def encrypt(plaintext, _p256dh, _auth, _opts)
      when byte_size(plaintext) > @max_plaintext_size do
    {:error, :payload_too_large}
  end

  def encrypt(plaintext, <<4, _::binary-size(64)>> = p256dh, auth, opts)
      when byte_size(auth) == @salt_length do
    salt = Keyword.get_lazy(opts, :salt, fn -> :crypto.strong_rand_bytes(@salt_length) end)

    {as_public, as_private} =
      Keyword.get_lazy(opts, :keypair, fn -> :crypto.generate_key(:ecdh, @curve) end)

    shared_secret = :crypto.compute_key(:ecdh, p256dh, as_private, @curve)

    # RFC 8291, section 3.3: the shared secret is combined with the
    # subscription's auth secret before the content encryption keys are derived.
    ikm =
      auth
      |> hkdf_extract(shared_secret)
      |> hkdf_expand(@key_info <> p256dh <> as_public, 32)

    prk = hkdf_extract(salt, ikm)
    cek = hkdf_expand(prk, @cek_info, @cek_length)
    nonce = hkdf_expand(prk, @nonce_info, @nonce_length)

    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(
        :aes_128_gcm,
        cek,
        nonce,
        # The single record is the last one, so it uses the 0x02 delimiter.
        plaintext <> <<2>>,
        "",
        @tag_length,
        true
      )

    header =
      <<salt::binary-size(@salt_length), @record_size::unsigned-big-integer-size(32),
        byte_size(as_public)::unsigned-integer-size(8), as_public::binary>>

    {:ok, header <> ciphertext <> tag}
  end

  def encrypt(_plaintext, _p256dh, _auth, _opts), do: {:error, :invalid_keys}

  @doc "The largest payload that fits into a single record."
  @spec max_payload_size :: pos_integer()
  def max_payload_size, do: @max_plaintext_size

  defp hkdf_extract(salt, ikm), do: :crypto.mac(:hmac, :sha256, salt, ikm)

  defp hkdf_expand(prk, info, length) do
    :crypto.mac(:hmac, :sha256, prk, info <> <<1>>) |> binary_part(0, length)
  end
end
