defmodule TeslaMate.Notifications.DispatcherTest do
  use ExUnit.Case, async: false

  alias TeslaMate.Notifications
  alias TeslaMate.Notifications.{Dispatcher, Event}

  defmodule EnabledTransport do
    @behaviour TeslaMate.Notifications.Transport

    @impl true
    def enabled?, do: true

    @impl true
    def deliver(event) do
      send(:dispatcher_test, {__MODULE__, event})
      :ok
    end
  end

  defmodule DisabledTransport do
    @behaviour TeslaMate.Notifications.Transport

    @impl true
    def enabled?, do: false

    @impl true
    def deliver(event) do
      send(:dispatcher_test, {__MODULE__, event})
      :ok
    end
  end

  defmodule CrashingTransport do
    @behaviour TeslaMate.Notifications.Transport

    @impl true
    def enabled?, do: true

    @impl true
    def deliver(_event), do: raise("boom")
  end

  setup do
    Process.register(self(), :dispatcher_test)
    start_supervised!({Task.Supervisor, name: TeslaMate.Notifications.TaskSupervisor})

    original = Application.get_env(:teslamate, TeslaMate.Notifications)
    on_exit(fn -> Application.put_env(:teslamate, TeslaMate.Notifications, original || []) end)

    :ok
  end

  defp configure(transports) do
    Application.put_env(:teslamate, TeslaMate.Notifications, transports: transports)
  end

  defp event, do: Event.new(:sentry_activity, car_id: 7, title: "Sentry Mode activity detected")

  test "defaults to the Web Push transport" do
    Application.put_env(:teslamate, TeslaMate.Notifications, [])

    assert Dispatcher.transports() == [TeslaMate.Notifications.WebPush]
  end

  test "hands the event to every enabled transport" do
    configure([EnabledTransport, DisabledTransport])

    assert :ok = Notifications.dispatch(event())

    assert_receive {EnabledTransport, %Event{type: :sentry_activity, car_id: 7}}
    refute_receive {DisabledTransport, _event}
  end

  test "delivers asynchronously" do
    configure([EnabledTransport])

    assert :ok = Notifications.dispatch(event())
    assert_receive {EnabledTransport, %Event{}}
  end

  test "delivers synchronously when asked to" do
    configure([EnabledTransport])

    assert :ok = Notifications.dispatch(event(), async: false)
    assert_received {EnabledTransport, %Event{}}
  end

  test "a failing transport does not stop the others" do
    configure([CrashingTransport, EnabledTransport])

    assert :ok = Notifications.dispatch(event(), async: false)
    assert_received {EnabledTransport, %Event{}}
  end

  test "enabled?/0 reflects the configured transports" do
    configure([DisabledTransport])
    refute Notifications.enabled?()

    configure([DisabledTransport, EnabledTransport])
    assert Notifications.enabled?()
  end

  describe "Event.new/2" do
    test "derives a tag per event type and car" do
      assert %Event{tag: "sentry_activity-7"} = event()
      assert %Event{tag: "test"} = Event.new(:test, title: "TeslaMate")
      assert %Event{tag: "custom"} = Event.new(:test, title: "TeslaMate", tag: "custom")
    end

    test "fills in defaults" do
      assert %Event{url: "/", urgency: :normal, ttl: 3600, body: nil, metadata: %{}} =
               Event.new(:test, title: "TeslaMate")

      assert %Event{timestamp: %DateTime{}} = Event.new(:test, title: "TeslaMate")
    end

    test "renders the service worker payload" do
      payload = Event.payload(Event.new(:test, title: "TeslaMate", body: "Works", url: "/x"))

      assert %{title: "TeslaMate", body: "Works", url: "/x", tag: "test", type: "test"} = payload
      assert is_binary(payload.timestamp)
    end
  end
end
