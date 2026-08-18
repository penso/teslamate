defmodule TeslaMate.Notifications.Transport do
  @moduledoc """
  A delivery channel for `TeslaMate.Notifications.Event`s.

  Transports own everything that is specific to how a notification reaches a
  device – endpoints, credentials, retries, subscription bookkeeping. The
  dispatcher only knows this behaviour.
  """

  alias TeslaMate.Notifications.Event

  @doc "Whether the transport is configured and has somewhere to deliver to."
  @callback enabled? :: boolean()

  @doc "Delivers an event. Errors are the transport's own business to log."
  @callback deliver(Event.t()) :: :ok | {:error, term()}
end
