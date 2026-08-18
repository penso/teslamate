defmodule TeslaMate.Notifications.WebPushTest do
  use TeslaMate.DataCase, async: false

  alias TeslaMate.Notifications
  alias TeslaMate.Notifications.{Event, Subscription, WebPush}

  @auth_secret :crypto.strong_rand_bytes(16)

  setup context do
    original = Application.get_env(:teslamate, TeslaMate.Notifications.WebPush)
    on_exit(fn -> Application.put_env(:teslamate, TeslaMate.Notifications.WebPush, original) end)

    keys = WebPush.Vapid.generate_keys()

    Application.put_env(:teslamate, TeslaMate.Notifications.WebPush,
      vapid_public_key: keys.public_key,
      vapid_private_key: keys.private_key,
      vapid_subject: "mailto:admin@example.com",
      client: WebPushClientMock
    )

    start_supervised!(
      {WebPushClientMock, pid: self(), responses: Map.get(context, :responses, [])}
    )

    :ok
  end

  defp subscribe(endpoint) do
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)

    {:ok, subscription} =
      Notifications.create_or_update_subscription(%{
        "endpoint" => endpoint,
        "keys" => %{
          "p256dh" => Base.url_encode64(public, padding: false),
          "auth" => Base.url_encode64(@auth_secret, padding: false)
        }
      })

    {subscription, private}
  end

  defp event(attrs \\ []) do
    Event.new(
      :sentry_activity,
      Keyword.merge(
        [
          car_id: 1,
          title: "Sentry Mode activity detected",
          body: "Model Y detected activity at Home",
          url: "/",
          urgency: :high,
          ttl: 900
        ],
        attrs
      )
    )
  end

  describe "deliver/1" do
    test "encrypts the payload for every enabled subscription" do
      {_subscription, private} = subscribe("https://web.push.apple.com/one")

      assert :ok = WebPush.deliver(event())

      assert_receive {WebPushClientMock, {:post, "https://web.push.apple.com/one", body, headers}}

      payload = TestHelper.decrypt_web_push(body, private, @auth_secret) |> Jason.decode!()

      assert payload["title"] == "Sentry Mode activity detected"
      assert payload["body"] == "Model Y detected activity at Home"
      assert payload["url"] == "/"
      assert payload["tag"] == "sentry_activity-1"
      assert payload["type"] == "sentry_activity"
      assert {:ok, _dt, _offset} = DateTime.from_iso8601(payload["timestamp"])

      headers = Map.new(headers)
      assert headers["content-encoding"] == "aes128gcm"
      assert headers["ttl"] == "900"
      assert headers["urgency"] == "high"
      assert "vapid t=" <> _rest = headers["authorization"]
    end

    test "delivers to every subscribed device" do
      subscribe("https://web.push.apple.com/one")
      subscribe("https://fcm.googleapis.com/fcm/send/two")

      assert :ok = WebPush.deliver(event())

      assert_receive {WebPushClientMock, {:post, "https://web.push.apple.com/one", _, _}}
      assert_receive {WebPushClientMock, {:post, "https://fcm.googleapis.com/fcm/send/two", _, _}}
    end

    test "skips disabled subscriptions" do
      subscribe("https://web.push.apple.com/one")
      :ok = Notifications.disable_subscription("https://web.push.apple.com/one")

      assert :ok = WebPush.deliver(event())

      refute_receive {WebPushClientMock, _action}
    end

    test "does nothing without VAPID keys" do
      subscribe("https://web.push.apple.com/one")

      Application.put_env(:teslamate, TeslaMate.Notifications.WebPush, client: WebPushClientMock)

      refute WebPush.enabled?()
      assert :ok = WebPush.deliver(event())
      refute_receive {WebPushClientMock, _action}
    end

    @tag responses: [{:ok, 410}]
    test "removes subscriptions the push service reports as gone" do
      subscribe("https://web.push.apple.com/one")

      assert :ok = WebPush.deliver(event())

      assert_receive {WebPushClientMock, {:post, _url, _body, _headers}}
      assert Notifications.list_subscriptions() == []
    end

    @tag responses: [{:ok, 404}]
    test "removes subscriptions the push service does not know" do
      subscribe("https://web.push.apple.com/one")

      assert :ok = WebPush.deliver(event())

      assert_receive {WebPushClientMock, {:post, _url, _body, _headers}}
      assert Notifications.list_subscriptions() == []
    end

    @tag responses: [{:ok, 429}, {:error, :timeout}, {:ok, 500}]
    test "keeps subscriptions on transient failures" do
      subscribe("https://web.push.apple.com/one")

      for _attempt <- 1..3 do
        assert :ok = WebPush.deliver(event())
        assert_receive {WebPushClientMock, {:post, _url, _body, _headers}}
      end

      assert [%Subscription{}] = Notifications.list_subscriptions()
    end

    @tag responses: [{:ok, 403}]
    test "keeps subscriptions when the push service rejects the VAPID token" do
      subscribe("https://web.push.apple.com/one")

      assert :ok = WebPush.deliver(event())

      assert_receive {WebPushClientMock, {:post, _url, _body, _headers}}
      assert [%Subscription{}] = Notifications.list_subscriptions()
    end
  end

  describe "deliver_to/2" do
    test "delivers to a single subscription" do
      {subscription, private} = subscribe("https://web.push.apple.com/one")
      subscribe("https://fcm.googleapis.com/fcm/send/two")

      assert :ok =
               WebPush.deliver_to(
                 subscription,
                 Event.new(:test,
                   title: "TeslaMate",
                   body: "Push notifications are working.",
                   url: "/"
                 )
               )

      assert_receive {WebPushClientMock,
                      {:post, "https://web.push.apple.com/one", body, _headers}}

      refute_receive {WebPushClientMock, {:post, "https://fcm.googleapis.com/fcm/send/two", _, _}}

      payload = TestHelper.decrypt_web_push(body, private, @auth_secret) |> Jason.decode!()
      assert payload["body"] == "Push notifications are working."
    end

    @tag responses: [{:ok, 410}]
    test "reports gone subscriptions" do
      {subscription, _private} = subscribe("https://web.push.apple.com/one")

      assert {:error, :gone} = WebPush.deliver_to(subscription, event())
      assert_receive {WebPushClientMock, {:post, _url, _body, _headers}}
    end

    test "fails on subscriptions with unusable keys" do
      subscription = %Subscription{
        endpoint: "https://web.push.apple.com/x",
        p256dh: "?",
        auth: "?"
      }

      assert {:error, :invalid_keys} = WebPush.deliver_to(subscription, event())
      refute_receive {WebPushClientMock, _action}
    end
  end

  describe "Notifications.deliver_to/2" do
    test "looks the subscription up by endpoint" do
      subscribe("https://web.push.apple.com/one")

      assert :ok = Notifications.deliver_to("https://web.push.apple.com/one", event())
      assert_receive {WebPushClientMock, {:post, "https://web.push.apple.com/one", _, _}}
    end

    test "reports unknown endpoints" do
      assert {:error, :not_found} = Notifications.deliver_to("https://example.com/nope", event())
    end
  end
end
