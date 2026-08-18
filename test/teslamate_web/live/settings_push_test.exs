defmodule TeslaMateWeb.SettingsPushLiveTest do
  use TeslaMateWeb.ConnCase, async: false

  alias TeslaMate.Notifications
  alias TeslaMate.Notifications.{Subscription, WebPush}

  @endpoint_url "https://web.push.apple.com/abcdef"
  @auth_secret :crypto.strong_rand_bytes(16)

  setup do
    original = Application.get_env(:teslamate, TeslaMate.Notifications.WebPush)
    on_exit(fn -> Application.put_env(:teslamate, TeslaMate.Notifications.WebPush, original) end)

    :ok
  end

  defp configure_vapid do
    keys = WebPush.Vapid.generate_keys()

    Application.put_env(:teslamate, TeslaMate.Notifications.WebPush,
      vapid_public_key: keys.public_key,
      vapid_private_key: keys.private_key,
      vapid_subject: "mailto:admin@example.com",
      client: WebPushClientMock
    )

    keys
  end

  defp subscription_params(overrides \\ %{}) do
    {public, _private} = :crypto.generate_key(:ecdh, :prime256v1)

    Map.merge(
      %{
        "endpoint" => @endpoint_url,
        "keys" => %{
          "p256dh" => Base.url_encode64(public, padding: false),
          "auth" => Base.url_encode64(@auth_secret, padding: false)
        },
        "user_agent" => "Mozilla/5.0"
      },
      overrides
    )
  end

  describe "without VAPID keys" do
    test "explains how to enable push notifications", %{conn: conn} do
      Application.put_env(:teslamate, TeslaMate.Notifications.WebPush, [])

      assert {:ok, _view, html} = live(conn, "/settings")

      assert html =~ "Push notifications are not configured"
      refute html =~ "Enable notifications"
    end
  end

  describe "with VAPID keys" do
    setup do
      keys = configure_vapid()
      {:ok, keys: keys}
    end

    test "renders the public key for the browser", %{conn: conn, keys: keys} do
      assert {:ok, _view, html} = live(conn, "/settings")

      assert [element] = html |> Floki.parse_document!() |> Floki.find("#push-notifications")

      assert Floki.attribute(element, "data-vapid-public-key") == [keys.public_key]
      assert Floki.attribute(element, "data-service-worker-path") == ["/service-worker.js"]
      assert Floki.attribute(element, "phx-hook") == ["PushNotifications"]
    end

    test "never renders the private key", %{conn: conn, keys: keys} do
      assert {:ok, _view, html} = live(conn, "/settings")

      refute html =~ keys.private_key
    end

    test "offers to enable notifications once the browser reports support", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, "/settings")

      html = render_hook(view, "push:state", %{"state" => "permission_not_requested"})

      assert html =~ "Enable notifications"
      refute html =~ "Send test notification"
    end

    test "asks iOS users to install the PWA first", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, "/settings")

      html = render_hook(view, "push:state", %{"state" => "requires_home_screen_install"})

      assert html =~ "add TeslaMate to your Home Screen"
      refute html =~ "Enable notifications"
    end

    test "reports blocked permissions", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, "/settings")

      html = render_hook(view, "push:state", %{"state" => "permission_denied"})

      assert html =~ "Notifications are blocked"
    end

    test "stores a subscription pushed by the browser", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, "/settings")

      html = render_hook(view, "push:subscribe", subscription_params())

      assert [%Subscription{endpoint: @endpoint_url, user_agent: "Mozilla/5.0"}] =
               Notifications.list_subscriptions()

      refute html =~ "was rejected"

      html = render_hook(view, "push:state", %{"state" => "subscribed"})
      assert html =~ "Send test notification"
      assert html =~ "Disable notifications"
    end

    test "reports rejected subscriptions", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, "/settings")

      html =
        render_hook(
          view,
          "push:subscribe",
          subscription_params(%{"endpoint" => "http://insecure.example.com"})
        )

      assert html =~ "was rejected"
      assert Notifications.list_subscriptions() == []
    end

    test "removes a subscription when the browser unsubscribes", %{conn: conn} do
      assert {:ok, view, _html} = live(conn, "/settings")

      render_hook(view, "push:subscribe", subscription_params())
      assert [%Subscription{}] = Notifications.list_subscriptions()

      render_hook(view, "push:unsubscribe", %{"endpoint" => @endpoint_url})
      assert Notifications.list_subscriptions() == []
    end

    test "sends a test notification to this device", %{conn: conn} do
      start_supervised!({WebPushClientMock, pid: self()})

      assert {:ok, view, _html} = live(conn, "/settings")

      render_hook(view, "push:subscribe", subscription_params())
      render_hook(view, "push:state", %{"state" => "subscribed"})

      html = render_hook(view, "push:test", %{"endpoint" => @endpoint_url})

      assert_receive {WebPushClientMock, {:post, @endpoint_url, _body, _headers}}
      assert html =~ "Test notification sent"
    end

    test "reports a failed test notification", %{conn: conn} do
      start_supervised!({WebPushClientMock, pid: self(), responses: [{:error, :timeout}]})

      assert {:ok, view, _html} = live(conn, "/settings")

      render_hook(view, "push:subscribe", subscription_params())
      render_hook(view, "push:state", %{"state" => "subscribed"})

      html = render_hook(view, "push:test", %{"endpoint" => @endpoint_url})

      assert html =~ "Could not deliver the test notification"
    end
  end
end
