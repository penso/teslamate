defmodule TeslaMate.Notifications.WebPush.VapidTest do
  use ExUnit.Case, async: false

  alias TeslaMate.Notifications.WebPush.Vapid

  setup do
    original = Application.get_env(:teslamate, TeslaMate.Notifications.WebPush)
    on_exit(fn -> Application.put_env(:teslamate, TeslaMate.Notifications.WebPush, original) end)

    keys = Vapid.generate_keys()
    configure(keys.public_key, keys.private_key, "mailto:admin@example.com")

    {:ok, keys: keys}
  end

  describe "generate_keys/0" do
    test "returns an uncompressed P-256 point and a 32 byte private key" do
      %{public_key: public, private_key: private} = Vapid.generate_keys()

      assert <<4, _::binary-size(64)>> = decode(public)
      assert byte_size(decode(private)) == 32
    end

    test "returns a different pair every time" do
      assert Vapid.generate_keys() != Vapid.generate_keys()
    end
  end

  describe "keys/0" do
    test "reports missing configuration", %{keys: _keys} do
      Application.put_env(:teslamate, TeslaMate.Notifications.WebPush, [])

      assert Vapid.keys() == {:error, :not_configured}
      refute Vapid.configured?()
      assert Vapid.public_key() == nil
    end

    test "reports unusable configuration" do
      configure("not-a-key", "neither-is-this", nil)

      assert Vapid.keys() == {:error, :invalid_keys}
      refute Vapid.configured?()
    end

    test "falls back to a default subject" do
      %{public_key: public, private_key: private} = Vapid.generate_keys()
      configure(public, private, nil)

      assert {:ok, %{subject: "mailto:teslamate@localhost"}} = Vapid.keys()
    end

    test "exposes the configured public key", %{keys: keys} do
      assert Vapid.configured?()
      assert Vapid.public_key() == keys.public_key
    end
  end

  describe "authorization/2" do
    test "signs a JWT for the endpoint's origin", %{keys: keys} do
      assert {:ok, header} =
               Vapid.authorization("https://web.push.apple.com/12345?q=1", now: 1000)

      assert ["vapid t=" <> jwt, "k=" <> key] = String.split(header, ", ")
      assert key == keys.public_key

      assert [protected, claims, signature] = String.split(jwt, ".")

      assert Jason.decode!(decode(protected)) == %{"typ" => "JWT", "alg" => "ES256"}

      assert Jason.decode!(decode(claims)) == %{
               "aud" => "https://web.push.apple.com",
               "exp" => 1000 + 12 * 60 * 60,
               "sub" => "mailto:admin@example.com"
             }

      assert byte_size(decode(signature)) == 64
      assert verify?(protected <> "." <> claims, decode(signature), decode(keys.public_key))
    end

    test "produces signatures that always verify", %{keys: keys} do
      public = decode(keys.public_key)

      for i <- 1..100 do
        assert {:ok, header} = Vapid.authorization("https://fcm.googleapis.com/fcm/send/#{i}")
        assert ["vapid t=" <> jwt, _key] = String.split(header, ", ")
        assert [protected, claims, signature] = String.split(jwt, ".")

        assert verify?(protected <> "." <> claims, decode(signature), public)
      end
    end

    test "fails without configuration" do
      Application.put_env(:teslamate, TeslaMate.Notifications.WebPush, [])

      assert Vapid.authorization("https://example.com/push") == {:error, :not_configured}
    end

    test "rejects endpoints without an origin" do
      assert Vapid.authorization("nonsense") == {:error, :invalid_endpoint}
    end
  end

  defp configure(public, private, subject) do
    Application.put_env(:teslamate, TeslaMate.Notifications.WebPush,
      vapid_public_key: public,
      vapid_private_key: private,
      vapid_subject: subject
    )
  end

  defp decode(value), do: Base.url_decode64!(value, padding: false)

  # JWS carries the raw R || S, `:crypto.verify/5` expects DER.
  defp verify?(message, <<r::binary-size(32), s::binary-size(32)>>, public_key) do
    der =
      :public_key.der_encode(
        :"ECDSA-Sig-Value",
        {:"ECDSA-Sig-Value", :binary.decode_unsigned(r), :binary.decode_unsigned(s)}
      )

    :crypto.verify(:ecdsa, :sha256, message, der, [public_key, :prime256v1])
  end
end
