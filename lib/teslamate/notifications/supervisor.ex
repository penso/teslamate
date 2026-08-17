defmodule TeslaMate.Notifications.Supervisor do
  @moduledoc """
  Supervises everything the notification subsystem needs at runtime.
  """

  use Supervisor

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    children = [
      {Task.Supervisor, name: TeslaMate.Notifications.TaskSupervisor}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
