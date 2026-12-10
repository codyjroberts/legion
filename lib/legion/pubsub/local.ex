defmodule Legion.PubSub.Local do
  @moduledoc """
  Keeps `Legion.PubSub` inside this Legion. Phoenix.PubSub would otherwise
  carry every broadcast to each node this one is joined to, and two Legions
  that had built the same thing would hear each other by accident. What is
  meant for other Legions goes on `Legion.Shared` instead.
  """
  @behaviour Phoenix.PubSub.Adapter

  @impl true
  def child_spec(_options), do: %{id: __MODULE__, start: {Function, :identity, [:ignore]}}

  @impl true
  def node_name(_adapter), do: node()

  # Phoenix.PubSub delivers to this node's subscribers itself.
  @impl true
  def broadcast(_adapter, _topic, _message, _dispatcher), do: :ok

  @impl true
  def direct_broadcast(_adapter, name, topic, message, dispatcher) do
    if name == node(),
      do: Phoenix.PubSub.local_broadcast(Legion.PubSub, topic, message, dispatcher),
      else: {:error, :local_only}
  end
end
