defmodule TeslaMate.Notifications.Dispatcher do
  @moduledoc """
  Fans a notification out to every configured transport.

  Delivery runs in supervised tasks so that callers – typically vehicle related
  processes – are never blocked on network I/O.
  """

  require Logger

  alias TeslaMate.Notifications.Event

  @task_supervisor TeslaMate.Notifications.TaskSupervisor

  @doc """
  Delivers `event` through every enabled transport.

  Returns `:ok` immediately; pass `async: false` to await delivery, which is
  mostly useful in tests.
  """
  @spec dispatch(Event.t(), keyword) :: :ok
  def dispatch(%Event{} = event, opts \\ []) do
    transports = Enum.filter(transports(), & &1.enabled?())

    if transports != [] do
      Logger.debug("Dispatching #{event.type} notification to #{length(transports)} transport(s)")
    end

    case Keyword.get(opts, :async, true) do
      true -> Enum.each(transports, &start_delivery(&1, event))
      false -> Enum.each(transports, &deliver(&1, event))
    end

    :ok
  end

  @doc "The transports notifications are delivered through."
  @spec transports :: [module]
  def transports do
    :teslamate
    |> Application.get_env(TeslaMate.Notifications, [])
    |> Keyword.get(:transports, [TeslaMate.Notifications.WebPush])
  end

  defp start_delivery(transport, event) do
    case Task.Supervisor.start_child(@task_supervisor, fn -> deliver(transport, event) end) do
      {:ok, _pid} ->
        :ok

      {:error, reason} ->
        Logger.warning("Could not start #{inspect(transport)} delivery: #{inspect(reason)}")
        :ok
    end
  end

  defp deliver(transport, event) do
    transport.deliver(event)
  catch
    kind, reason ->
      Logger.error(
        "#{inspect(transport)} failed to deliver #{event.type} notification: " <>
          Exception.format(kind, reason, __STACKTRACE__)
      )

      :ok
  end
end
