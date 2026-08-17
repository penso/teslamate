defmodule TeslaMate.Notifications.Sentry.FleetTelemetry.HandlerTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias TeslaMate.Notifications.Sentry.FleetTelemetry
  alias TeslaMate.Notifications.Sentry.FleetTelemetry.Handler

  # A message as published by the fleet-telemetry MQTT dispatcher:
  # <topic_base>/<VIN>/v/SentryMode with the JSON encoded value as payload.
  defp deliver(topic, payload) do
    assert {:ok, nil} = Handler.handle_message(topic, payload, nil)
    :ok
  end

  defp topic(vin, base \\ ["telemetry"]), do: base ++ [vin, "v", "SentryMode"]

  test "broadcasts the decoded state to the vehicle's topic" do
    vin = "5YJ000000000HD001"
    :ok = FleetTelemetry.subscribe(vin)

    deliver(topic(vin), ~s("SentryModeStateAware"))

    assert_receive {:sentry_mode, :aware}
  end

  test "accepts the bare enum names sent without prefer_typed" do
    vin = "5YJ000000000HD002"
    :ok = FleetTelemetry.subscribe(vin)

    deliver(topic(vin), ~s("Panic"))

    assert_receive {:sentry_mode, :panic}
  end

  test "tolerates a value that is not JSON encoded" do
    vin = "5YJ000000000HD003"
    :ok = FleetTelemetry.subscribe(vin)

    deliver(topic(vin), "Armed")

    assert_receive {:sentry_mode, :armed}
  end

  test "handles a topic base that contains slashes" do
    vin = "5YJ000000000HD004"
    :ok = FleetTelemetry.subscribe(vin)

    deliver(topic(vin, ["tesla", "fleet", "telemetry"]), ~s("SentryModeStateArmed"))

    assert_receive {:sentry_mode, :armed}
  end

  test "does not broadcast unreadable values" do
    vin = "5YJ000000000HD005"
    :ok = FleetTelemetry.subscribe(vin)

    log = capture_log(fn -> deliver(topic(vin), ~s("SentryModeStateSleeping")) end)

    assert log =~ "Ignoring unreadable Fleet Telemetry message"
    refute_receive {:sentry_mode, _state}
  end

  test "does not broadcast malformed topics" do
    vin = "5YJ000000000HD006"
    :ok = FleetTelemetry.subscribe(vin)

    capture_log(fn ->
      deliver([vin], ~s("SentryModeStateAware"))
      deliver(["telemetry", "v", "SentryMode"], ~s("SentryModeStateAware"))
    end)

    refute_receive {:sentry_mode, _state}
  end

  test "keeps the connection alive on bad input" do
    assert {:ok, :some_state} = Handler.handle_message(["nope"], "garbage", :some_state)
  end
end
