defmodule Legion.Peers do
  @moduledoc """
  Finds other Legions and joins them over Erlang distribution, so that what
  one builds can call and hear what another has built.

  Nothing happens unless this Legion was started as a distributed node. Then
  it looks, now and every half minute, for nodes with its own name on the
  machines it can see: those listed in `LEGION_PEERS`, and every machine
  online in its Tailscale network. A node that is no Legion, or holds another
  cookie, simply does not answer. Joined Legions are trusted completely: each
  can run any code on the others.
  """
  use GenServer

  @every :timer.seconds(30)

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "The Legions this one is joined to."
  def list, do: Node.list()

  @doc "The nodes worth trying that are not yet joined."
  def candidates do
    named = Application.get_env(:legion, :peers, [])
    Enum.uniq(named ++ tailnet()) -- [node() | Node.list()]
  end

  @doc """
  The node a Legion would have on each machine online in a Tailscale network,
  given what `tailscale status --json` reports.
  """
  def on_tailnet(status) do
    [name, _host] = node() |> Atom.to_string() |> String.split("@")

    for {_key, %{"Online" => true, "DNSName" => host}} <- status["Peer"] || %{}, host != "" do
      String.to_atom(name <> "@" <> String.trim_trailing(host, "."))
    end
  end

  defp tailnet do
    with true <- Application.get_env(:legion, :tailnet, true),
         tailscale when is_binary(tailscale) <- System.find_executable("tailscale"),
         {json, 0} <- System.cmd(tailscale, ["status", "--json"], stderr_to_stdout: true),
         {:ok, status} <- Jason.decode(json) do
      on_tailnet(status)
    else
      _no_tailnet -> []
    end
  end

  @impl true
  def init(nil) do
    if Node.alive?(), do: send(self(), :look)
    {:ok, nil}
  end

  @impl true
  def handle_info(:look, state) do
    Enum.each(candidates(), &Node.connect/1)
    Process.send_after(self(), :look, @every)
    {:noreply, state}
  end
end
