defmodule TeslaMate.Notifications.Sentry.Watchers do
  @moduledoc """
  Keeps one `Watcher` running per car on record.

  The set of cars is not fixed. A fresh install has none until the user signs
  in, and signing in restarts `TeslaMate.Vehicles` rather than the notification
  supervisor – so a set resolved once at startup would leave exactly the
  installs that have just been set up without a single watcher, silently, until
  TeslaMate itself is restarted.

  Reconciling rather than resolving once also keeps startup off the vehicle
  processes: the cars are read from the database, so a busy `TeslaMate.Vehicles`
  can neither delay nor, by timing out, bring down the boot of the notification
  subsystem.

  Reconciliation reads the running watchers back from the supervisor instead of
  from anything it remembers, so it is also how this process recovers from its
  own restart.
  """

  use GenServer

  require Logger

  alias TeslaMate.Log.Car
  alias TeslaMate.Notifications.Sentry.Watcher
  alias TeslaMate.Settings
  alias TeslaMate.Settings.CarSettings

  # `TeslaMate.Vehicles` is monitored, so this is a backstop rather than the
  # mechanism: it covers a car created while that supervisor stayed up.
  @default_interval :timer.minutes(1)
  @retry :timer.seconds(1)

  defstruct [:supervisor, :source, :vehicles, :cars, :interval, :monitor]

  alias __MODULE__, as: Data

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Starts and stops watchers so that one runs per car, and returns the ids of the
  cars it reconciled. Happens on its own; this is for asking it to happen now.
  """
  @spec reconcile(GenServer.server()) :: {:ok, [pos_integer]}
  def reconcile(server) do
    GenServer.call(server, :reconcile, :infinity)
  end

  @doc "The registered name of the watcher of `car_id`."
  @spec watcher(pos_integer) :: atom
  def watcher(car_id), do: :"#{Watcher}_#{car_id}"

  # Callbacks

  @impl true
  def init(opts) do
    data = %Data{
      supervisor: Keyword.fetch!(opts, :supervisor),
      source: Keyword.get(opts, :source, :polling),
      vehicles: Keyword.get(opts, :vehicles, TeslaMate.Vehicles),
      cars: Keyword.get(opts, :cars, &enabled_cars/0),
      interval: Keyword.get(opts, :interval, @default_interval)
    }

    {:ok, data, {:continue, :start}}
  end

  @impl true
  def handle_continue(:start, %Data{interval: interval} = data) do
    if interval > 0 do
      {:ok, _tref} = :timer.send_interval(interval, :reconcile)
    end

    data = monitor(data)
    _car_ids = reconcile_watchers(data)

    {:noreply, data}
  end

  @impl true
  def handle_call(:reconcile, _from, %Data{} = data) do
    {:reply, {:ok, reconcile_watchers(data)}, data}
  end

  @impl true
  def handle_info(:reconcile, %Data{} = data) do
    _car_ids = reconcile_watchers(data)
    {:noreply, data}
  end

  def handle_info(:monitor, %Data{} = data) do
    {:noreply, remonitor(data)}
  end

  # `TeslaMate.Vehicles` is restarted on sign in and sign out, which is exactly
  # when cars appear and disappear, so it going down is the cue to look again.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %Data{monitor: ref} = data) do
    {:noreply, remonitor(%Data{data | monitor: nil})}
  end

  def handle_info(_message, %Data{} = data), do: {:noreply, data}

  # Private

  # Reconciles once `TeslaMate.Vehicles` is back, and not before: waiting out its
  # `init/1` is the whole point, and there is nothing to wait on until it exists.
  defp remonitor(%Data{} = data) do
    case monitor(data) do
      %Data{monitor: nil} = data ->
        data

      %Data{} = data ->
        _car_ids = reconcile_watchers(data)
        data
    end
  end

  defp monitor(%Data{vehicles: name} = data) do
    case Process.whereis(name) do
      nil ->
        Process.send_after(self(), :monitor, @retry)
        data

      pid ->
        %Data{data | monitor: Process.monitor(pid)}
    end
  end

  defp reconcile_watchers(%Data{} = data) do
    :ok = await_vehicles(data)

    cars = Map.new(data.cars.(), fn %Car{id: id, vin: vin} -> {id, vin} end)
    running = Map.new(cars, fn {car_id, _vin} -> {car_id, Process.whereis(watcher(car_id))} end)

    stop_others(data, running |> Map.values() |> MapSet.new())

    # A watcher its supervisor is in the middle of restarting has no registered
    # name yet, so it reads as missing here and one of the two starts loses with
    # `{:already_started, _}`. That is logged and corrected on the next pass.
    Enum.each(running, fn
      {car_id, nil} -> start_watcher(data, car_id, Map.fetch!(cars, car_id))
      {_car_id, pid} when is_pid(pid) -> :ok
    end)

    cars |> Map.keys() |> Enum.sort()
  end

  # The cars TeslaMate logs – a superset of what `TeslaMate.Vehicles` runs a
  # process for, which is drawn from the Tesla account rather than the database.
  # An extra watcher is inert, a missing one is not. A car whose logging has been
  # turned off is left out though: it has no summaries to watch, and with a
  # broker configured it would otherwise still be subscribed to by VIN and
  # notify for a car deliberately switched off.
  defp enabled_cars do
    for %CarSettings{enabled: true, car: %Car{} = car} <- Settings.get_car_settings(), do: car
  end

  # Cars are created while `TeslaMate.Vehicles` starts, and a supervisor answers
  # no calls until it has. Waiting that out is what keeps a reconcile that races
  # a sign in from reading the database just before the new cars are written.
  defp await_vehicles(%Data{vehicles: name}) do
    _ = Supervisor.count_children(name)
    :ok
  catch
    :exit, _reason -> :ok
  end

  # Whatever is running that is not the watcher of a car on record: the watcher
  # of a car since removed, or one left behind by a restart of this process.
  defp stop_others(%Data{supervisor: supervisor}, keep) do
    for {_id, pid, _type, _modules} <- DynamicSupervisor.which_children(supervisor),
        is_pid(pid),
        not MapSet.member?(keep, pid) do
      _ = DynamicSupervisor.terminate_child(supervisor, pid)
    end

    :ok
  end

  defp start_watcher(%Data{} = data, car_id, vin) do
    spec = {Watcher, [car_id: car_id, vin: vin, source: data.source, name: watcher(car_id)]}

    case DynamicSupervisor.start_child(data.supervisor, spec) do
      {:ok, _pid} ->
        :ok

      otherwise ->
        Logger.warning("Could not watch Sentry Mode: #{inspect(otherwise)}", car_id: car_id)
        :ok
    end
  end
end
