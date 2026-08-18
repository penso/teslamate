defmodule TeslaMate.Notifications.Supervisor do
  @moduledoc """
  Supervises everything the notification subsystem needs at runtime: the task
  supervisor delivery runs in, and the per-vehicle event producers.

  Starts after `TeslaMate.Vehicles`, whose summaries the producers subscribe to,
  but does not depend on it having any: the producers track it as it is
  restarted.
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
        if(Keyword.get(opts, :sentry, true), do: {Sentry, Keyword.delete(opts, :sentry)})
      ]
      |> Enum.reject(&is_nil/1)

    Supervisor.init(children, strategy: :one_for_one)
  end
end
