defmodule Legion do
  @moduledoc "Paths, the model, and the fence that generated code runs behind."

  def home, do: Application.fetch_env!(:legion, :home)

  @doc "A directory generated code may keep its own files in."
  def data_dir do
    path = Path.join(home(), "data")
    File.mkdir_p!(path)
    path
  end

  @doc """
  Whether the holder of this address may talk to Legion. With no owners
  configured everyone who can reach the page may, which suits localhost.
  """
  def operator?(email) do
    owners = Application.fetch_env!(:legion, :owners)
    owners == [] or (is_binary(email) and String.downcase(email) in owners)
  end

  @doc """
  Runs generated code behind a fence: in its own process, with a time limit,
  with raises caught and compiler diagnostics collected. `fun` returns
  `{:ok, text}` or `{:error, text}`, and so does this.
  """
  def attempt(fun, timeout) do
    task =
      Task.Supervisor.async_nolink(Legion.Tasks, fn ->
        {{status, text}, diagnostics} =
          Code.with_diagnostics(fn ->
            try do
              fun.()
            rescue
              error -> {:error, Exception.format(:error, error, Enum.take(__STACKTRACE__, 6))}
            catch
              kind, reason -> {:error, Exception.format(kind, reason, Enum.take(__STACKTRACE__, 6))}
            end
          end)

        notes =
          Enum.map_join(diagnostics, "\n", fn diagnostic ->
            line = with {line, _column} <- diagnostic.position, do: line
            "#{diagnostic.severity} on line #{line}: #{diagnostic.message}"
          end)

        {status, clip(String.trim(text <> "\n" <> notes))}
      end)

    case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      {:exit, reason} -> {:error, "crashed: " <> Exception.format_exit(reason)}
      nil -> {:error, "timed out after #{div(timeout, 1000)}s"}
    end
  end

  @clip 8_000

  defp clip(text) when byte_size(text) > @clip,
    do: binary_part(text, 0, @clip) <> "\n… (#{byte_size(text) - @clip} more bytes)"

  defp clip(text), do: text
end
