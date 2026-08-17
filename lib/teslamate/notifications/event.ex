defmodule TeslaMate.Notifications.Event do
  @moduledoc """
  A transport agnostic notification.

  Events carry the already rendered, user facing `title` and `body`: whichever
  part of TeslaMate knows about a vehicle event also knows how to describe it,
  while transports stay ignorant of Tesla semantics.
  """

  @type type :: atom()

  @type t :: %__MODULE__{
          type: type,
          car_id: pos_integer() | nil,
          title: String.t(),
          body: String.t() | nil,
          url: String.t(),
          tag: String.t() | nil,
          urgency: :very_low | :low | :normal | :high,
          ttl: non_neg_integer(),
          timestamp: DateTime.t(),
          metadata: map()
        }

  @enforce_keys [:type, :title]
  defstruct [
    :type,
    :car_id,
    :title,
    :body,
    :tag,
    url: "/",
    urgency: :normal,
    ttl: 3600,
    timestamp: nil,
    metadata: %{}
  ]

  @doc """
  Builds an event.

      iex> TeslaMate.Notifications.Event.new(:test, title: "Hi").type
      :test
  """
  @spec new(type, keyword | map) :: t
  def new(type, attrs \\ []) when is_atom(type) do
    attrs = Map.new(attrs)

    %__MODULE__{
      type: type,
      title: Map.fetch!(attrs, :title),
      body: Map.get(attrs, :body),
      car_id: Map.get(attrs, :car_id),
      url: Map.get(attrs, :url, "/"),
      tag: Map.get(attrs, :tag) || default_tag(type, Map.get(attrs, :car_id)),
      urgency: Map.get(attrs, :urgency, :normal),
      ttl: Map.get(attrs, :ttl, 3600),
      timestamp: Map.get(attrs, :timestamp) || DateTime.utc_now(),
      metadata: Map.get(attrs, :metadata, %{})
    }
  end

  @doc """
  The JSON payload handed to the service worker.
  """
  @spec payload(t) :: map
  def payload(%__MODULE__{} = event) do
    %{
      title: event.title,
      body: event.body,
      url: event.url,
      tag: event.tag,
      type: Atom.to_string(event.type),
      timestamp: DateTime.to_iso8601(event.timestamp)
    }
  end

  defp default_tag(type, nil), do: Atom.to_string(type)
  defp default_tag(type, car_id), do: "#{type}-#{car_id}"
end
