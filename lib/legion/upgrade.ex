defmodule Legion.Upgrade do
  @moduledoc """
  Upgrades the kernel in place. After a new build has replaced the kernel's
  compiled files on disk, `run/0` loads every module that changed into the
  running VM, so Legion gains the new kernel without restarting and without
  ending a turn in progress.

  `start/0` does the whole job from inside Legion: it fetches dependencies,
  rebuilds from the source Legion was built from, and loads the result. The
  composer's `/upgrade` command and the model both use it.

  Only Legion's own modules can be replaced in place. If the build changed
  anything else, such as a dependency, Legion waits for the turn in progress,
  then shuts down so that its service manager starts it again on the new
  build. A change to `config/runtime.exs` alone is not noticed and needs a
  restart by hand.
  """

  @turn_grace :timer.minutes(10)

  alias Legion.Mind

  @doc """
  Rebuilds and loads the kernel in the background, reporting in the
  conversation. It runs apart from any turn, so stopping a turn cannot leave a
  build half written. Returns `{:error, :running}` if one is under way.
  """
  def start do
    pid = spawn(fn -> receive(do: (:go -> report())) end)

    try do
      Process.register(pid, __MODULE__)
      send(pid, :go)
      :ok
    rescue
      ArgumentError ->
        Process.exit(pid, :kill)
        {:error, :running}
    end
  end

  defp report do
    id = Mind.entry(:step, "upgrade kernel", :running)

    case rebuild() do
      {:ok, []} ->
        Mind.update(id, status: :ok, text: "upgrade kernel: already up to date")

      {:ok, modules} ->
        Mind.update(id, status: :ok, text: "upgrade kernel: replaced " <> Enum.map_join(modules, ", ", &inspect/1))

      {:error, why} ->
        Mind.update(id, status: :error, text: "upgrade kernel failed: " <> why)

      {:restart, modules} ->
        restart(id, modules)
    end
  end

  # systemd sets INVOCATION_ID for what it runs, and will start Legion again.
  # Without it nothing would, so the person is told instead.
  defp restart(id, modules) do
    what = "#{length(modules)} modules outside the kernel changed"

    if System.get_env("INVOCATION_ID") do
      Mind.update(id, status: :ok, text: "upgrade kernel: #{what}, so I am restarting on the new build")
      wait_for_turn(System.monotonic_time(:millisecond) + @turn_grace)
      System.stop(0)
    else
      Mind.update(id, status: :ok, text: "upgrade kernel: built, but #{what}. Restart me to finish.")
    end
  end

  defp wait_for_turn(deadline) do
    if Mind.snapshot().busy and System.monotonic_time(:millisecond) < deadline do
      Process.sleep(1_000)
      wait_for_turn(deadline)
    end
  end

  @doc """
  Builds from source, then loads what changed. Returns `{:ok, modules}` for the
  kernel modules it replaced, `{:restart, modules}` if modules outside the
  kernel changed and nothing was loaded, or `{:error, text}`.
  """
  def rebuild do
    source = source()
    mix = System.find_executable("mix")

    cond do
      not File.exists?(Path.join(source, "mix.exs")) -> {:error, "there is no kernel source at #{source}"}
      mix == nil -> {:error, "mix is not installed on this machine"}
      true -> build(mix, source)
    end
  end

  # A release is built inside its source, at _build/prod/rel/legion. Under Mix
  # the source is where Legion was started.
  defp source do
    case System.get_env("RELEASE_ROOT") do
      nil -> File.cwd!()
      root -> Path.expand("../../../..", root)
    end
  end

  defp build(mix, source) do
    {steps, env} =
      case System.get_env("RELEASE_ROOT") do
        nil ->
          {[["compile"]], []}

        root ->
          {[["deps.get", "--only", "prod"], ["release", "--overwrite"]], [{"MIX_ENV", "prod"} | outside_release(root)]}
      end

    failed =
      Enum.find_value(steps, fn args ->
        case System.cmd(mix, args, cd: source, env: env, stderr_to_stdout: true) do
          {_output, 0} -> nil
          {output, _status} -> String.slice(output, -2000, 2000)
        end
      end)

    cond do
      failed -> {:error, failed}
      (foreign = foreign_changes()) != [] -> {:restart, foreign}
      true -> run()
    end
  end

  # Loaded modules whose file changed or went away, other than the kernel's.
  defp foreign_changes do
    kernel = MapSet.new(on_disk(), &elem(&1, 0))
    for {module, status} <- :code.module_status(), status in [:modified, :removed], module not in kernel, do: module
  end

  # The build must use the machine's Erlang, not the copy inside the release
  # that is running it, so the release's own settings are kept from it.
  defp outside_release(root) do
    path = System.get_env("PATH", "") |> String.split(":") |> Enum.reject(&String.starts_with?(&1, root))
    release = for {name, _} <- System.get_env(), String.starts_with?(name, "RELEASE_"), do: {name, nil}
    [{"PATH", Enum.join(path, ":")}, {"ROOTDIR", nil}, {"BINDIR", nil}, {"EMU", nil}, {"PROGNAME", nil} | release]
  end

  @doc "Loads the kernel modules that differ from the files on disk. Returns `{:ok, modules}`."
  def run do
    changed = MapSet.new(:code.modified_modules())

    # Mind holds long-lived state, so it is held still while its code changes
    # and then told to bring that state up to date.
    :ok = :sys.suspend(Legion.Mind)

    loaded =
      for {module, file} <- on_disk(), not :erlang.module_loaded(module) or module in changed, reload(module, file) do
        module
      end

    result = :sys.change_code(Legion.Mind, Legion.Mind, nil, [])
    :ok = :sys.resume(Legion.Mind)
    :ok = result

    {:ok, loaded}
  end

  defp on_disk do
    for file <- Path.wildcard(Path.join(Application.app_dir(:legion, "ebin"), "*.beam")) do
      {file |> Path.basename(".beam") |> String.to_atom(), file}
    end
  end

  # The file is read here because a release caches its directory listings, so
  # the code server cannot find a module that is new since boot. A process
  # still running the version before last keeps a module from being replaced;
  # it is left alone and the module is picked up by a later run.
  defp reload(module, file) do
    :code.soft_purge(module) and
      match?({:module, _}, :code.load_binary(module, String.to_charlist(file), File.read!(file)))
  end
end
