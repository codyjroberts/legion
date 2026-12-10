defmodule Legion.Checks do
  @moduledoc """
  The tests Legion writes for itself. A library module may export `check/0`,
  which exercises the module and raises if something is wrong. Every check
  runs after each `define_module`, so a change that breaks something elsewhere
  is reported at once.
  """

  @timeout 5_000

  @doc "Runs every check and returns one line for each that fails."
  def run do
    Legion.Library.list()
    |> Enum.filter(&("check/0" in &1.exports))
    |> Task.async_stream(&{&1.module, try_check(&1.module)}, timeout: :infinity, max_concurrency: 8)
    |> Enum.flat_map(fn
      {:ok, {_module, :ok}} -> []
      {:ok, {module, {:error, why}}} -> ["#{inspect(module)}.check/0: #{String.slice(why, 0, 400)}"]
    end)
  end

  defp try_check(module) do
    result =
      Legion.attempt(
        fn ->
          case module.check() do
            bad when bad in [false, nil, :error] or (is_tuple(bad) and elem(bad, 0) == :error) ->
              {:error, "returned #{inspect(bad, limit: 20)}"}

            _passed ->
              {:ok, ""}
          end
        end,
        @timeout
      )

    with {:ok, _} <- result, do: :ok
  end
end
