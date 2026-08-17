defmodule TeslaMate.Notifications.WebPush.Client do
  @moduledoc """
  The HTTP transport used to talk to push services.

  Exists so that tests can observe requests without hitting the network. The
  default implementation reuses TeslaMate's Finch pool.
  """

  @type headers :: [{String.t(), String.t()}]

  @callback post(url :: String.t(), body :: binary, headers) ::
              {:ok, status :: pos_integer()} | {:error, term()}

  @doc "The configured client implementation."
  @spec impl :: module
  def impl do
    :teslamate
    |> Application.get_env(TeslaMate.Notifications.WebPush, [])
    |> Keyword.get(:client, __MODULE__.Finch)
  end
end

defmodule TeslaMate.Notifications.WebPush.Client.Finch do
  @moduledoc false

  @behaviour TeslaMate.Notifications.WebPush.Client

  @receive_timeout 15_000

  @impl true
  def post(url, body, headers) do
    case TeslaMate.HTTP.post(url, body, headers: headers, receive_timeout: @receive_timeout) do
      {:ok, %Finch.Response{status: status}} -> {:ok, status}
      {:error, reason} -> {:error, reason}
    end
  end
end
