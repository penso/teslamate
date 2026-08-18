defmodule TeslaMate.Notifications.WebPush.EncryptionTest do
  use ExUnit.Case, async: true

  alias TeslaMate.Notifications.WebPush.Encryption

  # https://www.rfc-editor.org/rfc/rfc8291#section-5
  @plaintext "When I grow up, I want to be a watermelon"
  @ua_public "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"
  @as_public "BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8"
  @as_private "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"
  @auth "BTBZMqHH6r4Tts7J_aSIgg"
  @salt "DGv6ra1nlYgDCS1FRnbzlw"
  @expected "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLoc" <>
              "InmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLV" <>
              "WGNWQexSgSxsj_Qulcy4a-fN"

  describe "encrypt/4" do
    test "reproduces the test vector of RFC 8291" do
      assert {:ok, body} =
               Encryption.encrypt(@plaintext, decode(@ua_public), decode(@auth),
                 salt: decode(@salt),
                 keypair: {decode(@as_public), decode(@as_private)}
               )

      assert Base.url_encode64(body, padding: false) == @expected
    end

    test "produces a record the subscriber can decrypt" do
      {public, private} = :crypto.generate_key(:ecdh, :prime256v1)
      auth = :crypto.strong_rand_bytes(16)

      assert {:ok, body} = Encryption.encrypt(@plaintext, public, auth)
      assert TestHelper.decrypt_web_push(body, private, auth) == @plaintext
    end

    test "uses a fresh salt and key pair for every message" do
      {public, _private} = :crypto.generate_key(:ecdh, :prime256v1)
      auth = :crypto.strong_rand_bytes(16)

      assert {:ok, first} = Encryption.encrypt(@plaintext, public, auth)
      assert {:ok, second} = Encryption.encrypt(@plaintext, public, auth)
      assert first != second
    end

    test "writes the aes128gcm header" do
      {public, _private} = :crypto.generate_key(:ecdh, :prime256v1)

      assert {:ok, body} = Encryption.encrypt("hi", public, :crypto.strong_rand_bytes(16))

      assert <<_salt::binary-size(16), 4096::unsigned-big-integer-size(32), 65,
               key_id::binary-size(65), _ciphertext::binary>> = body

      assert <<4, _::binary-size(64)>> = key_id
    end

    test "rejects keys that are not a P-256 point and a 16 byte secret" do
      {public, _private} = :crypto.generate_key(:ecdh, :prime256v1)
      auth = :crypto.strong_rand_bytes(16)

      assert {:error, :invalid_keys} = Encryption.encrypt("hi", <<1, 2, 3>>, auth)
      assert {:error, :invalid_keys} = Encryption.encrypt("hi", public, <<1, 2, 3>>)
    end

    test "rejects payloads that do not fit into a single record" do
      {public, _private} = :crypto.generate_key(:ecdh, :prime256v1)
      auth = :crypto.strong_rand_bytes(16)
      payload = String.duplicate("a", Encryption.max_payload_size() + 1)

      assert {:error, :payload_too_large} = Encryption.encrypt(payload, public, auth)

      assert {:ok, _body} =
               Encryption.encrypt(
                 String.duplicate("a", Encryption.max_payload_size()),
                 public,
                 auth
               )
    end
  end

  defp decode(value), do: Base.url_decode64!(value, padding: false)
end
