defmodule WebPushClientMock do
  @moduledoc """
  Records Web Push requests and replays canned responses.

  Responses are consumed in order and default to `{:ok, 201}` once exhausted.
  """

  use GenServer

  @behaviour TeslaMate.Notifications.WebPush.Client

  defstruct [:pid, responses: []]
  alias __MODULE__, as: State

  # API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl TeslaMate.Notifications.WebPush.Client
  def post(url, body, headers), do: GenServer.call(__MODULE__, {:post, url, body, headers})

  # Callbacks

  @impl GenServer
  def init(opts) do
    {:ok, %State{pid: Keyword.fetch!(opts, :pid), responses: Keyword.get(opts, :responses, [])}}
  end

  @impl GenServer
  def handle_call({:post, _url, _body, _headers} = action, _from, %State{} = state) do
    send(state.pid, {__MODULE__, action})

    {response, responses} =
      case state.responses do
        [response | rest] -> {response, rest}
        [] -> {{:ok, 201}, []}
      end

    {:reply, response, %State{state | responses: responses}}
  end
end
