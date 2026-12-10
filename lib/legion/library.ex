defmodule Legion.Library do
  @moduledoc """
  Every module Legion has written for itself: loaded in the VM, listed for the
  model, and saved as a plain `.ex` file so a restart can bring it back.
  """
  use Agent
  require Logger

  @compile_timeout 30_000

  def start_link(_opts), do: Agent.start_link(&load/0, name: __MODULE__)

  @doc """
  Compiles one module into the running VM. The previous version keeps running
  unless the new one compiles.
  """
  def define(source) do
    with {:ok, module, doc} <- parse(source),
         :ok <- ownable(module),
         {:ok, warnings} <- compile(source, module) |> or_keep(module) do
      File.mkdir_p!(dir())
      File.write!(path(module), source)
      Agent.update(__MODULE__, &Map.put(&1, module, %{source: source, doc: doc}))
      {:ok, %{module: module, doc: doc, exports: exports(module), warnings: warnings}}
    end
  end

  def list do
    __MODULE__
    |> Agent.get(& &1)
    |> Enum.sort()
    |> Enum.map(fn {module, %{doc: doc}} ->
      %{module: module, doc: doc, exports: exports(module)}
    end)
  end

  @doc "Finds a library module by its name, without minting atoms."
  def resolve(name) do
    name = name |> to_string() |> String.replace_prefix("Elixir.", "")

    case Enum.find(Agent.get(__MODULE__, &Map.keys/1), &(inspect(&1) == name)) do
      nil -> {:error, "#{name} is not in the library."}
      module -> {:ok, module}
    end
  end

  def read(name) do
    with {:ok, module} <- resolve(name) do
      {:ok, Agent.get(__MODULE__, & &1[module].source)}
    end
  end

  def delete(name) do
    with {:ok, module} <- resolve(name) do
      unload(module)
      File.rm(path(module))
      Agent.update(__MODULE__, &Map.delete(&1, module))
    end
  end

  @doc "Reloads the library from disk."
  def restore, do: Agent.update(__MODULE__, fn _ -> load() end, :infinity)

  @doc "Forgets everything: the blank canvas."
  def reset do
    Agent.update(__MODULE__, fn modules ->
      Enum.each(Map.keys(modules), &unload/1)
      File.rm_rf!(dir())
      %{}
    end)
  end

  defp dir, do: Path.join(Legion.home(), "modules")
  defp path(module), do: Path.join(dir(), inspect(module) <> ".ex")

  defp unload(module) do
    :code.purge(module)
    :code.delete(module)
  end

  @doc "The module a source defines and the first line of its @moduledoc."
  def parse(source) do
    case Code.string_to_quoted(source) do
      {:ok, {:defmodule, _, [{:__aliases__, _, parts}, _body]} = ast} ->
        {:ok, Module.concat(parts), moduledoc(ast)}

      {:ok, _other} ->
        {:error, "Send exactly one top-level defmodule per call."}

      {:error, {location, message, token}} ->
        message = if is_tuple(message), do: Tuple.to_list(message) |> Enum.join(), else: message
        {:error, "syntax error on line #{location[:line]}: #{message}#{token}"}
    end
  end

  defp moduledoc(ast) do
    {_ast, doc} =
      Macro.prewalk(ast, "", fn
        {:@, _, [{:moduledoc, _, [text]}]} = node, "" when is_binary(text) -> {node, text}
        node, doc -> {node, doc}
      end)

    doc |> String.trim() |> String.split("\n") |> hd()
  end

  defp ownable(module) do
    cond do
      match?(["Legion" | _], Module.split(module)) ->
        {:error, "#{inspect(module)} cannot be defined: Legion.* is the kernel."}

      Agent.get(__MODULE__, &Map.has_key?(&1, module)) ->
        :ok

      Code.ensure_loaded?(module) ->
        {:error, "#{inspect(module)} cannot be replaced: it already exists outside the library."}

      true ->
        :ok
    end
  end

  defp compile(source, module) do
    Legion.attempt(
      fn ->
        Code.compile_string(source, inspect(module) <> ".ex")
        {:ok, ""}
      end,
      @compile_timeout
    )
  end

  # From Elixir 1.20 a module that fails to compile is unloaded, and the
  # version that was running goes with it. The library still has that
  # version's source, so it is compiled again and carries on.
  defp or_keep({:ok, _warnings} = compiled, _module), do: compiled

  defp or_keep({:error, _reason} = failed, module) do
    kept = Agent.get(__MODULE__, & &1[module])
    if kept && not Code.ensure_loaded?(module), do: compile(kept.source, module)
    failed
  end

  defp exports(module) do
    if Code.ensure_loaded?(module) do
      for {name, arity} <- module.__info__(:functions),
          not String.starts_with?(Atom.to_string(name), "__"),
          do: "#{name}/#{arity}"
    else
      []
    end
  end

  # Modules may need one another at compile time, so keep compiling whatever
  # is left until a whole pass makes no progress.
  defp load do
    sources = dir() |> Path.join("*.ex") |> Path.wildcard() |> Enum.map(&File.read!/1)
    load(sources, %{})
  end

  defp load([], loaded), do: loaded

  defp load(sources, loaded) do
    {failed, loaded} =
      Enum.reduce(sources, {[], loaded}, fn source, {failed, loaded} ->
        with {:ok, module, doc} <- parse(source),
             {:ok, _warnings} <- compile(source, module) do
          {failed, Map.put(loaded, module, %{source: source, doc: doc})}
        else
          {:error, reason} -> {[{source, reason} | failed], loaded}
        end
      end)

    if length(failed) == length(sources) do
      for {_source, reason} <- failed, do: Logger.warning("Legion could not restore a module: #{reason}")
      loaded
    else
      load(Enum.map(failed, &elem(&1, 0)), loaded)
    end
  end
end
