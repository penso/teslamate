defmodule TeslaMate.Notifications.Supervisor do
  @moduledoc """
  Supervises everything the notification subsystem needs at runtime: the task
  supervisor delivery runs in, and the per-vehicle event producers.

  Must be started after `TeslaMate.Vehicles`, whose processes the producers
  subscribe to.
  """

  use Supervisor

  alias TeslaMate.Notifications.Sentry

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    children =
      [
        {Task.Supervisor, name: TeslaMate.Notifications.TaskSupervisor},
        if(Keyword.get(opts, :sentry, true), do: {Sentry, Keyword.take(opts, [:car_ids])})
      ]
      |> Enum.reject(&is_nil/1)

    Supervisor.init(children, strategy: :one_for_one)
  end
end
