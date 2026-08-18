defmodule TeslaMate.Notifications.SubscriptionsTest do
  use TeslaMate.DataCase, async: true

  alias TeslaMate.Notifications
  alias TeslaMate.Notifications.Subscription

  @endpoint_url "https://web.push.apple.com/abcdef"
  @p256dh "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"
  @auth "BTBZMqHH6r4Tts7J_aSIgg"

  defp attrs(overrides \\ %{}) do
    Map.merge(
      %{
        "endpoint" => @endpoint_url,
        "keys" => %{"p256dh" => @p256dh, "auth" => @auth},
        "user_agent" => "Mozilla/5.0"
      },
      overrides
    )
  end

  describe "create_or_update_subscription/1" do
    test "stores a subscription in the shape the browser sends" do
      assert {:ok, %Subscription{} = subscription} =
               Notifications.create_or_update_subscription(attrs())

      assert subscription.endpoint == @endpoint_url
      assert subscription.p256dh == @p256dh
      assert subscription.auth == @auth
      assert subscription.user_agent == "Mozilla/5.0"
      assert subscription.enabled
    end

    test "accepts flat keys as well" do
      assert {:ok, %Subscription{p256dh: @p256dh}} =
               Notifications.create_or_update_subscription(%{
                 "endpoint" => @endpoint_url,
                 "p256dh" => @p256dh,
                 "auth" => @auth
               })
    end

    test "replaces the keys of a known endpoint instead of duplicating it" do
      # What a browser hands out after re-subscribing: same endpoint, new keys.
      {public, _private} = :crypto.generate_key(:ecdh, :prime256v1)
      other = Base.url_encode64(public, padding: false)

      assert {:ok, %Subscription{id: id}} = Notifications.create_or_update_subscription(attrs())

      assert {:ok, %Subscription{id: ^id, p256dh: ^other, user_agent: "Safari"}} =
               Notifications.create_or_update_subscription(
                 attrs(%{
                   "keys" => %{"p256dh" => other, "auth" => @auth},
                   "user_agent" => "Safari"
                 })
               )

      assert [%Subscription{id: ^id}] = Notifications.list_subscriptions()
    end

    test "keeps subscriptions of different devices apart" do
      assert {:ok, _} = Notifications.create_or_update_subscription(attrs())

      assert {:ok, _} =
               Notifications.create_or_update_subscription(
                 attrs(%{"endpoint" => "https://fcm.googleapis.com/fcm/send/xyz"})
               )

      assert length(Notifications.list_subscriptions()) == 2
    end

    test "ignores unknown fields" do
      assert {:ok, %Subscription{} = subscription} =
               Notifications.create_or_update_subscription(
                 attrs(%{
                   "id" => 42,
                   "expirationTime" => nil,
                   "inserted_at" => ~U[2000-01-01 00:00:00Z]
                 })
               )

      assert subscription.id != 42
    end

    test "rejects endpoints that are not https URLs" do
      for endpoint <- ["http://insecure.example.com/push", "not a url", ""] do
        assert {:error, %Ecto.Changeset{} = changeset} =
                 Notifications.create_or_update_subscription(attrs(%{"endpoint" => endpoint}))

        assert changeset.errors[:endpoint]
      end
    end

    test "rejects malformed keys" do
      assert {:error, changeset} =
               Notifications.create_or_update_subscription(
                 attrs(%{"keys" => %{"p256dh" => "too-short", "auth" => @auth}})
               )

      assert %{p256dh: ["must be 65 base64url encoded bytes"]} = errors_on(changeset)

      assert {:error, changeset} =
               Notifications.create_or_update_subscription(
                 attrs(%{"keys" => %{"p256dh" => @p256dh, "auth" => "nope"}})
               )

      assert %{auth: ["must be 16 base64url encoded bytes"]} = errors_on(changeset)
    end

    test "requires the keys to be present" do
      assert {:error, changeset} =
               Notifications.create_or_update_subscription(%{"endpoint" => @endpoint_url})

      assert %{p256dh: ["can't be blank"], auth: ["can't be blank"]} = errors_on(changeset)
    end

    test "truncates over-long user agents" do
      assert {:ok, %Subscription{user_agent: user_agent}} =
               Notifications.create_or_update_subscription(
                 attrs(%{"user_agent" => String.duplicate("x", 500)})
               )

      assert byte_size(user_agent) == 255
    end

    test "truncates on a character boundary" do
      # Three bytes per character, so a cut by byte count lands inside one and
      # leaves a string Postgres refuses – by raising, not by failing the
      # changeset. The endpoint is client controlled, so this is reachable.
      assert {:ok, %Subscription{user_agent: user_agent}} =
               Notifications.create_or_update_subscription(
                 attrs(%{"user_agent" => String.duplicate("あ", 500)})
               )

      assert String.valid?(user_agent)
      assert String.length(user_agent) == 255
    end

    test "does not re-enable a disabled subscription" do
      assert {:ok, _} = Notifications.create_or_update_subscription(attrs())
      :ok = Notifications.disable_subscription(@endpoint_url)

      # What every browser does when the settings page is opened.
      assert {:ok, _} = Notifications.create_or_update_subscription(attrs())

      assert %Subscription{enabled: false} = Notifications.get_subscription(@endpoint_url)
    end
  end

  describe "listing" do
    test "only enabled subscriptions are delivered to" do
      assert {:ok, _} = Notifications.create_or_update_subscription(attrs())

      assert {:ok, _} =
               Notifications.create_or_update_subscription(
                 attrs(%{"endpoint" => "https://fcm.googleapis.com/fcm/send/xyz"})
               )

      assert Notifications.count_enabled_subscriptions() == 2

      :ok = Notifications.disable_subscription(@endpoint_url)

      assert [%Subscription{endpoint: "https://fcm.googleapis.com/fcm/send/xyz"}] =
               Notifications.list_enabled_subscriptions()

      assert Notifications.count_enabled_subscriptions() == 1
      assert length(Notifications.list_subscriptions()) == 2
    end
  end

  describe "delete_subscription/1" do
    test "removes a subscription" do
      assert {:ok, _} = Notifications.create_or_update_subscription(attrs())
      assert :ok = Notifications.delete_subscription(@endpoint_url)
      assert Notifications.list_subscriptions() == []
    end

    test "is a no-op for unknown endpoints" do
      assert :ok = Notifications.delete_subscription("https://example.com/nope")
      assert :ok = Notifications.delete_subscription(nil)
      assert :ok = Notifications.disable_subscription(nil)
    end
  end

  describe "keys/1" do
    test "decodes the subscription keys" do
      assert {:ok, %Subscription{} = subscription} =
               Notifications.create_or_update_subscription(attrs())

      assert {:ok, %{p256dh: <<4, _::binary-size(64)>>, auth: auth}} =
               Subscription.keys(subscription)

      assert byte_size(auth) == 16
    end

    test "rejects keys that did not go through the changeset" do
      assert {:error, :invalid_keys} =
               Subscription.keys(%Subscription{p256dh: "nope", auth: "nope"})
    end
  end

  describe "inspect/1" do
    test "does not leak the subscription keys" do
      inspected = inspect(%Subscription{endpoint: @endpoint_url, p256dh: @p256dh, auth: @auth})

      refute inspected =~ @p256dh
      refute inspected =~ @auth
      assert inspected =~ @endpoint_url
    end
  end
end
