defmodule TeslaMate.Notifications.Sentry.WatcherTest do
  use ExUnit.Case, async: true

  alias TeslaMate.Log.Car
  alias TeslaMate.Notifications.Event
  alias TeslaMate.Notifications.Sentry.{FleetTelemetry, Watcher}
  alias TeslaMate.Vehicles.Vehicle.Summary

  @car_id 42

  defp start_watcher(name, opts \\ []) do
    notifications = :"notifications_#{name}"
    vehicles = :"vehicles_#{name}"

    start_supervised!({NotificationsMock, name: notifications, pid: self()})
    start_supervised!({VehiclesMock, name: vehicles, pid: self()})

    pid =
      start_supervised!(
        {Watcher,
         Keyword.merge(
           [
             car_id: @car_id,
             aware_cooldown: 0,
             panic_cooldown: 0,
             deps_notifications: {NotificationsMock, notifications},
             deps_vehicles: {VehiclesMock, vehicles}
           ],
           opts
         )}
      )

    assert_receive {VehiclesMock, {:subscribe_to_summary, @car_id}}

    pid
  end

  defp summary(attrs) do
    struct!(
      %Summary{car: %Car{id: @car_id, name: "Model Y"}, display_name: "Model Y", state: :online},
      attrs
    )
  end

  defp armed, do: summary(sentry_mode: true, center_display_state: 0)
  defp recording, do: summary(sentry_mode: true, center_display_state: 7)

  # Forces a round trip so every sent message has been handled.
  defp feed(pid, messages) do
    Enum.each(messages, &send(pid, &1))
    _state = :sys.get_state(pid)
    :ok
  end

  describe "polling source" do
    test "armed -> recording notifies" do
      pid = start_watcher(:polled)

      :ok = feed(pid, [armed(), recording()])

      assert_receive {NotificationsMock, {:dispatch, %Event{type: :sentry_aware} = event}}
      assert event.car_id == @car_id
      assert event.title == "Sentry Mode activity detected"
      assert event.body == "Model Y detected activity while parked."
    end

    test "includes the geo-fence" do
      pid = start_watcher(:polled_geofence)

      :ok =
        feed(pid, [
          summary(sentry_mode: true, center_display_state: 0, geofence: "Home"),
          summary(sentry_mode: true, center_display_state: 7, geofence: "Home")
        ])

      assert_receive {NotificationsMock, {:dispatch, %Event{} = event}}
      assert event.body == "Model Y detected activity at Home."
    end

    test "starting up mid-recording stays silent" do
      pid = start_watcher(:polled_startup)

      :ok = feed(pid, [recording()])

      refute_receive {NotificationsMock, {:dispatch, %Event{}}}
    end

    test "ignores telemetry broadcasts" do
      pid = start_watcher(:polled_ignores_telemetry)

      :ok = feed(pid, [armed(), {:sentry_mode, :panic}])

      refute_receive {NotificationsMock, {:dispatch, %Event{}}}
    end

    test "ignores unrelated messages" do
      pid = start_watcher(:polled_unrelated)

      :ok = feed(pid, [:something_else, armed(), recording()])

      assert_receive {NotificationsMock, {:dispatch, %Event{type: :sentry_aware}}}
    end
  end

  describe "fleet telemetry source" do
    test "reacts to broadcast states, not to the summary" do
      vin = "5YJ000000000FT001"
      pid = start_watcher(:telemetry, source: :fleet_telemetry, vin: vin)

      # A summary that would mean "recording" under polling must not notify.
      :ok = feed(pid, [armed(), recording()])
      refute_receive {NotificationsMock, {:dispatch, %Event{}}}

      :ok = FleetTelemetry.broadcast(vin, :armed)
      :ok = FleetTelemetry.broadcast(vin, :aware)
      _state = :sys.get_state(pid)

      assert_receive {NotificationsMock, {:dispatch, %Event{type: :sentry_aware} = event}}
      assert event.body == "Model Y detected activity while parked."
    end

    test "reports an alarm" do
      vin = "5YJ000000000FT002"
      pid = start_watcher(:telemetry_panic, source: :fleet_telemetry, vin: vin)

      :ok = feed(pid, [summary(sentry_mode: true, geofence: "Work")])

      :ok = FleetTelemetry.broadcast(vin, :armed)
      :ok = FleetTelemetry.broadcast(vin, :panic)
      _state = :sys.get_state(pid)

      assert_receive {NotificationsMock, {:dispatch, %Event{type: :sentry_panic} = event}}
      assert event.title == "Tesla alarm triggered"
      assert event.body == "Sentry Mode raised an alarm on Model Y at Work."
    end

    test "only listens to its own vehicle" do
      pid = start_watcher(:telemetry_scoped, source: :fleet_telemetry, vin: "5YJ000000000FT003")

      :ok = FleetTelemetry.broadcast("5YJ000000000FT003", :armed)
      :ok = FleetTelemetry.broadcast("5YJ999999999OTHER", :panic)
      _state = :sys.get_state(pid)

      refute_receive {NotificationsMock, {:dispatch, %Event{}}}
    end

    test "a replayed retained message after a restart stays silent" do
      vin = "5YJ000000000FT004"
      pid = start_watcher(:telemetry_retained, source: :fleet_telemetry, vin: vin)

      :ok = FleetTelemetry.broadcast(vin, :panic)
      _state = :sys.get_state(pid)

      refute_receive {NotificationsMock, {:dispatch, %Event{}}}
    end
  end

  describe "topic/1" do
    test "is scoped per VIN" do
      assert FleetTelemetry.topic("A") != FleetTelemetry.topic("B")
      assert FleetTelemetry.topic("A") =~ "A"
    end
  end
end
