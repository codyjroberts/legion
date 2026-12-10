defmodule Legion.Application do
  @moduledoc """
  The kernel's supervision tree. Order matters: the mind needs the library and
  follows the hive, so that if a crash-looping generated process brings the
  hive down the mind restarts with it and starts its processes again.
  """

  use Application

  @impl true
  def start(_type, _args) do
    Code.compiler_options(ignore_module_conflict: true)

    result =
      Supervisor.start_link(
        [
          # One bus stays inside this Legion and one reaches every Legion joined to it.
          Supervisor.child_spec({Phoenix.PubSub, name: Legion.PubSub, adapter: Legion.PubSub.Local}, id: Legion.PubSub),
          Supervisor.child_spec({Phoenix.PubSub, name: Legion.Shared}, id: Legion.Shared),
          {Task.Supervisor, name: Legion.Tasks},
          Legion.Library,
          Legion.Web.Endpoint,
          {DynamicSupervisor, name: Legion.Hive, max_restarts: 30, max_seconds: 10},
          Legion.Mind,
          Legion.Peers
        ],
        strategy: :rest_for_one,
        name: Legion.Supervisor
      )

    # Settles the model now, so that the first message does not wait for the choice.
    IO.puts("Legion is waiting at #{Legion.Web.Endpoint.url()}/, using #{Legion.Model.get().spec}")
    result
  end
end
