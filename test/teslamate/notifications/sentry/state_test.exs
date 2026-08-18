defmodule TeslaMate.Notifications.Sentry.StateTest do
  use ExUnit.Case, async: true

  alias TeslaMate.Log.Car
  alias TeslaMate.Notifications.Event
  alias TeslaMate.Notifications.Sentry.State
  alias TeslaMate.Vehicles.Vehicle.Summary

  defp new(opts), do: State.new(Keyword.merge([aware_cooldown: 0, panic_cooldown: 0], opts))

  # Feeds a sequence of states and collects the notifications it produces.
  defp run(sequence, opts \\ []) do
    {events, _state} =
      Enum.reduce(sequence, {[], new(opts)}, fn next, {events, state} ->
        case State.update(state, next, Keyword.get(opts, :now, 0)) do
          {:notify, type, state} -> {events ++ [type], state}
          {:ignore, state} -> {events, state}
        end
      end)

    events
  end

  describe "from_summary/1" do
    test "maps the polled fields onto the Fleet Telemetry vocabulary" do
      assert State.from_summary(%Summary{sentry_mode: nil}) == :unknown
      assert State.from_summary(%Summary{sentry_mode: false}) == :off
      assert State.from_summary(%Summary{sentry_mode: true}) == :armed
      assert State.from_summary(%Summary{sentry_mode: true, center_display_state: 0}) == :armed
      assert State.from_summary(%Summary{sentry_mode: true, center_display_state: 7}) == :aware
    end

    test "a display that is on for another reason is not activity" do
      assert State.from_summary(%Summary{sentry_mode: true, center_display_state: 2}) == :armed
    end
  end

  describe "from_telemetry/1" do
    test "parses the prefixed enum names" do
      assert State.from_telemetry("SentryModeStateUnknown") == {:ok, :unknown}
      assert State.from_telemetry("SentryModeStateOff") == {:ok, :off}
      assert State.from_telemetry("SentryModeStateIdle") == {:ok, :idle}
      assert State.from_telemetry("SentryModeStateArmed") == {:ok, :armed}
      assert State.from_telemetry("SentryModeStateAware") == {:ok, :aware}
      assert State.from_telemetry("SentryModeStatePanic") == {:ok, :panic}
      assert State.from_telemetry("SentryModeStateQuiet") == {:ok, :quiet}
    end

    test "parses the bare names sent without prefer_typed" do
      assert State.from_telemetry("Armed") == {:ok, :armed}
      assert State.from_telemetry("Aware") == {:ok, :aware}
      assert State.from_telemetry("Panic") == {:ok, :panic}
      assert State.from_telemetry(" quiet ") == {:ok, :quiet}
    end

    test "rejects anything else" do
      assert State.from_telemetry("Sleeping") == :error
      assert State.from_telemetry("") == :error
      assert State.from_telemetry(nil) == :error
      assert State.from_telemetry(4) == :error
      assert State.from_telemetry(%{"value" => "Aware"}) == :error
    end
  end

  describe "transitions that notify" do
    test "armed -> aware" do
      assert run([:armed, :aware]) == [:sentry_aware]
    end

    test "armed -> panic" do
      assert run([:armed, :panic]) == [:sentry_panic]
    end

    test "aware -> panic" do
      assert run([:armed, :aware, :panic]) == [:sentry_aware, :sentry_panic]
    end

    test "quiet -> panic" do
      assert run([:off, :quiet, :panic]) == [:sentry_panic]
    end

    test "a second incident after returning to armed" do
      assert run([:armed, :aware, :armed, :aware]) == [:sentry_aware, :sentry_aware]
    end
  end

  describe "transitions that stay silent" do
    test "arming and disarming" do
      assert run([:off, :armed]) == []
      assert run([:off, :idle, :armed]) == []
      assert run([:armed, :off]) == []
      assert run([:armed, :idle]) == []
      assert run([:armed, :quiet]) == []
    end

    test "aware -> armed, i.e. the incident ending" do
      assert run([:armed, :aware, :armed]) == [:sentry_aware]
    end

    test "repeated identical states" do
      assert run([:armed, :armed, :armed]) == []
      assert run([:armed, :aware, :aware, :aware]) == [:sentry_aware]
      assert run([:armed, :panic, :panic, :panic]) == [:sentry_panic]
    end

    test "anything coming out of unknown, including panic" do
      assert run([:unknown, :armed]) == []
      assert run([:unknown, :aware]) == []
      assert run([:unknown, :panic]) == []
    end

    test "a vehicle that never reports sentry mode" do
      assert run([:unknown, :unknown, :unknown]) == []
    end
  end

  describe "readings that say nothing" do
    test "an unknown reading does not erase what is known" do
      # A sleeping or offline vehicle polls as `sentry_mode: nil`, and it can do
      # so between arming and the alarm going off. Recording that as a state
      # would make the alarm look like the first thing ever seen, and first
      # sightings never notify.
      assert run([:armed, :unknown, :panic]) == [:sentry_panic]
      assert run([:armed, :unknown, :aware]) == [:sentry_aware]
    end

    test "an unknown reading leaves the recorded state alone" do
      assert {:ignore, %State{sentry_state: :armed} = armed} = State.update(new([]), :armed, 0)
      assert {:ignore, %State{sentry_state: :armed}} = State.update(armed, :unknown, 0)
    end
  end

  describe "throttling" do
    test "activity is throttled for the cooldown" do
      state = State.new(aware_cooldown: 60_000, panic_cooldown: 0)

      assert {:ignore, state} = State.update(state, :armed, 0)
      assert {:notify, :sentry_aware, state} = State.update(state, :aware, 0)
      assert {:ignore, state} = State.update(state, :armed, 10_000)
      assert {:ignore, state} = State.update(state, :aware, 10_000)
      assert {:ignore, state} = State.update(state, :armed, 59_000)
      assert {:notify, :sentry_aware, _state} = State.update(state, :aware, 61_000)
    end

    test "an alarm is not suppressed by the activity cooldown" do
      state = State.new(aware_cooldown: :timer.minutes(5), panic_cooldown: 0)

      assert {:ignore, state} = State.update(state, :armed, 0)
      assert {:notify, :sentry_aware, state} = State.update(state, :aware, 0)
      assert {:notify, :sentry_panic, _state} = State.update(state, :panic, 1_000)
    end

    test "alarms only deduplicate a repeated event" do
      state = State.new(aware_cooldown: 0, panic_cooldown: 10_000)

      assert {:ignore, state} = State.update(state, :armed, 0)
      assert {:notify, :sentry_panic, state} = State.update(state, :panic, 0)
      assert {:ignore, state} = State.update(state, :armed, 5_000)
      assert {:ignore, state} = State.update(state, :panic, 5_000)
      assert {:ignore, state} = State.update(state, :armed, 20_000)
      assert {:notify, :sentry_panic, _state} = State.update(state, :panic, 21_000)
    end

    test "a zero cooldown disables throttling" do
      assert run([:armed, :aware, :armed, :aware, :armed, :aware]) ==
               [:sentry_aware, :sentry_aware, :sentry_aware]
    end
  end

  describe "event/2" do
    test "describes detected activity" do
      event = State.event(:sentry_aware, car_id: 1, name: "Model Y", geofence: "Home")

      assert %Event{type: :sentry_aware, car_id: 1, urgency: :high, tag: "sentry_aware-1"} = event
      assert event.title == "Sentry Mode activity detected"
      assert event.body == "Model Y detected activity at Home."
      assert event.metadata == %{name: "Model Y", geofence: "Home"}
    end

    test "describes an alarm" do
      event = State.event(:sentry_panic, car_id: 2, name: "Model 3", geofence: nil)

      assert %Event{type: :sentry_panic, car_id: 2, urgency: :high} = event
      assert event.title == "Tesla alarm triggered"
      assert event.body == "Sentry Mode raised an alarm on Model 3."
    end

    test "falls back to a generic name" do
      assert %Event{body: "Your Tesla detected activity while parked."} =
               State.event(:sentry_aware, car_id: 1)

      assert %Event{body: "Sentry Mode raised an alarm on Your Tesla at Work."} =
               State.event(:sentry_panic, car_id: 1, geofence: "Work")
    end

    test "keeps an alarm around longer than an activity notice" do
      assert State.event(:sentry_aware, car_id: 1).ttl <
               State.event(:sentry_panic, car_id: 1).ttl
    end
  end

  describe "new/1" do
    test "reads the cooldowns from the application environment" do
      original = Application.get_env(:teslamate, TeslaMate.Notifications.Sentry)

      on_exit(fn ->
        Application.put_env(:teslamate, TeslaMate.Notifications.Sentry, original || [])
      end)

      Application.put_env(:teslamate, TeslaMate.Notifications.Sentry,
        aware_cooldown_ms: 1234,
        panic_cooldown_ms: 42
      )

      assert %State{aware_cooldown: 1234, panic_cooldown: 42} = State.new()
      assert %State{aware_cooldown: 7} = State.new(aware_cooldown: 7)
    end

    test "starts out unknown" do
      assert %State{sentry_state: :unknown, notified_at: %{}} = State.new()
    end
  end

  test "the summary is only used for context, never trusted for a car struct" do
    summary = %Summary{sentry_mode: true, center_display_state: 7, car: %Car{id: 1, name: "X"}}

    assert State.from_summary(summary) == :aware
  end
end
