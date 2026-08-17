defmodule NotificationsMock do
  @moduledoc """
  Captures dispatched notification events.
  """

  use GenServer

  defstruct [:pid]
  alias __MODULE__, as: State

  # API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :name))
  end

  def dispatch(name, event), do: GenServer.call(name, {:dispatch, event})

  # Callbacks

  @impl true
  def init(opts) do
    {:ok, %State{pid: Keyword.fetch!(opts, :pid)}}
  end

  @impl true
  def handle_call({:dispatch, _event} = action, _from, %State{pid: pid} = state) do
    send(pid, {__MODULE__, action})
    {:reply, :ok, state}
  end
end
