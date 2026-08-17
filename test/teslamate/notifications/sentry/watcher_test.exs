defmodule TeslaMate.Notifications.Sentry.WatcherTest do
  use ExUnit.Case, async: true

  alias TeslaMate.Log.Car
  alias TeslaMate.Notifications.Event
  alias TeslaMate.Notifications.Sentry.Watcher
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
             cooldown: 0,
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
      %Summary{
        car: %Car{id: @car_id, name: "Model Y"},
        display_name: "Model Y",
        state: :online
      },
      attrs
    )
  end

  defp off, do: summary(sentry_mode: false)
  defp armed, do: summary(sentry_mode: true, center_display_state: 0)
  defp recording, do: summary(sentry_mode: true, center_display_state: 7)
  defp unknown, do: summary(sentry_mode: nil)

  defp feed(pid, summaries) do
    Enum.each(summaries, &send(pid, &1))
    # Force a round trip so every message has been handled.
    _state = :sys.get_state(pid)
    :ok
  end

  describe "notifying transitions" do
    test "armed -> recording emits a sentry activity event" do
      pid = start_watcher(:armed_to_recording)

      :ok = feed(pid, [armed(), recording()])

      assert_receive {NotificationsMock,
                      {:dispatch,
                       %Event{
                         type: :sentry_activity,
                         car_id: @car_id,
                         title: "Sentry Mode activity detected",
                         urgency: :high,
                         tag: "sentry_activity-42"
                       } = event}}

      assert event.body == "Model Y detected activity while parked."
    end

    test "includes the geo-fence when the vehicle is inside one" do
      pid = start_watcher(:with_geofence)

      :ok =
        feed(pid, [
          summary(sentry_mode: true, center_display_state: 0, geofence: "Home"),
          summary(sentry_mode: true, center_display_state: 7, geofence: "Home")
        ])

      assert_receive {NotificationsMock, {:dispatch, %Event{} = event}}
      assert event.body == "Model Y detected activity at Home."
      assert event.metadata == %{name: "Model Y", geofence: "Home"}
    end

    test "falls back to a generic name" do
      pid = start_watcher(:without_name)

      :ok =
        feed(pid, [
          %Summary{sentry_mode: true, center_display_state: 0},
          %Summary{sentry_mode: true, center_display_state: 7}
        ])

      assert_receive {NotificationsMock, {:dispatch, %Event{} = event}}
      assert event.body == "Your Tesla detected activity while parked."
    end
  end

  describe "transitions that must stay silent" do
    test "unknown -> armed" do
      pid = start_watcher(:unknown_to_armed)

      :ok = feed(pid, [unknown(), armed()])

      refute_receive {NotificationsMock, {:dispatch, %Event{}}}
    end

    test "off -> armed" do
      pid = start_watcher(:off_to_armed)

      :ok = feed(pid, [off(), armed()])

      refute_receive {NotificationsMock, {:dispatch, %Event{}}}
    end

    test "armed -> off" do
      pid = start_watcher(:armed_to_off)

      :ok = feed(pid, [armed(), off()])

      refute_receive {NotificationsMock, {:dispatch, %Event{}}}
    end

    test "recording -> armed" do
      pid = start_watcher(:recording_to_armed)

      :ok = feed(pid, [armed(), recording()])
      assert_receive {NotificationsMock, {:dispatch, %Event{}}}

      :ok = feed(pid, [armed()])
      refute_receive {NotificationsMock, {:dispatch, %Event{}}}
    end

    test "starting up while a recording is already in progress" do
      pid = start_watcher(:startup_while_recording)

      :ok = feed(pid, [recording()])

      refute_receive {NotificationsMock, {:dispatch, %Event{}}}
    end

    test "a vehicle that does not report sentry mode" do
      pid = start_watcher(:no_sentry_support)

      :ok = feed(pid, [unknown(), unknown(), unknown()])

      refute_receive {NotificationsMock, {:dispatch, %Event{}}}
    end
  end

  describe "deduplication" do
    test "a repeated summary does not notify twice" do
      pid = start_watcher(:repeated)

      :ok = feed(pid, [armed(), recording(), recording(), recording()])

      assert_receive {NotificationsMock, {:dispatch, %Event{}}}
      refute_receive {NotificationsMock, {:dispatch, %Event{}}}
    end

    test "the cooldown suppresses repeated incidents" do
      pid = start_watcher(:cooldown, cooldown: :timer.minutes(5))

      :ok = feed(pid, [armed(), recording()])
      assert_receive {NotificationsMock, {:dispatch, %Event{}}}

      :ok = feed(pid, [armed(), recording(), armed(), recording()])
      refute_receive {NotificationsMock, {:dispatch, %Event{}}}
    end

    test "an elapsed cooldown allows the next incident through" do
      pid = start_watcher(:cooldown_elapsed, cooldown: 1)

      :ok = feed(pid, [armed(), recording()])
      assert_receive {NotificationsMock, {:dispatch, %Event{}}}

      Process.sleep(5)

      :ok = feed(pid, [armed(), recording()])
      assert_receive {NotificationsMock, {:dispatch, %Event{}}}
    end
  end

  test "ignores unrelated messages" do
    pid = start_watcher(:unrelated)

    send(pid, :something_else)
    :ok = feed(pid, [armed(), recording()])

    assert_receive {NotificationsMock, {:dispatch, %Event{}}}
  end
end
