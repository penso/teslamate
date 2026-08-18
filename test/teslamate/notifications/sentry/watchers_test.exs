defmodule TeslaMate.Notifications.Sentry.WatchersTest do
  # Shared mode: the watchers query the database from their own processes.
  use TeslaMate.DataCase, async: false

  alias TeslaMate.Log
  alias TeslaMate.Log.Car
  alias TeslaMate.Notifications.Sentry.Watchers
  alias TeslaMate.Settings.CarSettings

  defp car(id), do: %Car{id: id, vin: "5YJ0000000000#{id}"}

  defp create_car(attrs, settings) do
    {:ok, %Car{} = car} =
      %Car{settings: settings}
      |> Car.changeset(attrs)
      |> Log.create_or_update_car()

    car
  end

  # `interval: 0` turns the periodic backstop off, so every test drives the
  # reconciliation it means to observe.
  defp start_watchers(name, cars, opts \\ []) do
    supervisor = :"#{name}_watcher_supervisor"
    vehicles = Keyword.get(opts, :vehicles, :"#{name}_vehicles")

    {:ok, agent} = Agent.start_link(fn -> cars end)

    start_supervised!({DynamicSupervisor, name: supervisor, strategy: :one_for_one})

    start_supervised!(
      {Watchers,
       name: name,
       supervisor: supervisor,
       vehicles: vehicles,
       cars: fn -> Agent.get(agent, & &1) end,
       interval: 0}
    )

    %{name: name, cars: agent, supervisor: supervisor, vehicles: vehicles}
  end

  defp watching(%{name: name}) do
    {:ok, car_ids} = Watchers.reconcile(name)
    car_ids
  end

  defp watcher(car_id), do: Process.whereis(Watchers.watcher(car_id))

  test "starts one watcher per car" do
    ctx = start_watchers(:watchers_per_car, [car(101), car(102)])

    assert watching(ctx) == [101, 102]
    assert is_pid(watcher(101))
    assert is_pid(watcher(102))
  end

  test "picks up cars that appear after it started" do
    # A fresh install boots signed out, so there is nothing to watch yet – and
    # the cars are only created once the user signs in.
    ctx = start_watchers(:watchers_fresh_install, [])

    assert watching(ctx) == []

    Agent.update(ctx.cars, fn _ -> [car(111)] end)

    assert watching(ctx) == [111]
    assert is_pid(watcher(111))
  end

  test "stops watching a car that is gone" do
    ctx = start_watchers(:watchers_removed_car, [car(121)])

    assert watching(ctx) == [121]
    pid = watcher(121)

    Agent.update(ctx.cars, fn _ -> [] end)

    assert watching(ctx) == []
    refute Process.alive?(pid)
  end

  test "replaces a watcher that is no longer running" do
    ctx = start_watchers(:watchers_dead_watcher, [car(131)])

    assert watching(ctx) == [131]

    # As if its supervisor had given up on restarting it.
    :ok = DynamicSupervisor.terminate_child(ctx.supervisor, watcher(131))
    assert is_nil(watcher(131))

    assert watching(ctx) == [131]
    assert is_pid(watcher(131))
  end

  test "watches the cars TeslaMate logs, and only those" do
    logged = create_car(%{eid: 1001, vid: 1001, vin: "5YJ00000000001001"}, %CarSettings{})

    _disabled =
      create_car(%{eid: 1002, vid: 1002, vin: "5YJ00000000001002"}, %CarSettings{enabled: false})

    # No `cars:` override: this is the source the application runs with.
    supervisor = :watchers_enabled_only_supervisor

    start_supervised!({DynamicSupervisor, name: supervisor, strategy: :one_for_one})

    start_supervised!(
      {Watchers,
       name: :watchers_enabled_only,
       supervisor: supervisor,
       vehicles: :watchers_enabled_only_vehicles,
       interval: 0}
    )

    assert {:ok, car_ids} = Watchers.reconcile(:watchers_enabled_only)
    assert car_ids == [logged.id]
    assert is_pid(watcher(logged.id))
  end

  test "reconciles when the vehicle supervisor is restarted" do
    name = :watchers_vehicles_restart
    vehicles = :"#{name}_vehicles"

    {:ok, _pid} = Supervisor.start_link([], strategy: :one_for_one, name: vehicles)

    ctx = start_watchers(name, [], vehicles: vehicles)
    assert watching(ctx) == []

    # Signing in creates the cars and restarts TeslaMate.Vehicles – not this
    # supervisor, which is why watching it is what keeps the two in step.
    Agent.update(ctx.cars, fn _ -> [car(141)] end)
    :ok = Supervisor.stop(vehicles, :normal)
    {:ok, _pid} = Supervisor.start_link([], strategy: :one_for_one, name: vehicles)

    # Whether the new supervisor is already registered when the :DOWN arrives is
    # a race; losing it means waiting out one retry before the monitor is back.
    TestHelper.eventually(fn -> assert is_pid(watcher(141)) end, attempts: 30, delay: 100)
  end
end
