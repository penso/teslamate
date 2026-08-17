defmodule TeslaMate.Notifications.Sentry do
  @moduledoc """
  Supervises one `Watcher` per vehicle.

  Like `TeslaMate.Mqtt.PubSub`, the set of vehicles is resolved once at startup;
  the supervisor is restarted together with `TeslaMate.Vehicles` when cars are
  added or removed.
  """

  use Supervisor

  alias __MODULE__.Watcher
  alias TeslaMate.Vehicles

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    children =
      opts
      |> Keyword.get_lazy(:car_ids, &car_ids/0)
      |> Enum.map(&{Watcher, [car_id: &1]})

    Supervisor.init(children, strategy: :one_for_one)
  end

  defp car_ids do
    Enum.map(Vehicles.list(), & &1.car.id)
  end
end
