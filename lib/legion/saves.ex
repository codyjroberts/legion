defmodule Legion.Saves do
  @moduledoc """
  Named copies of everything Legion has become: its library, hooks, styling,
  notes, conversation and data. Saving one, resetting and loading it later
  brings that Legion back whole. They are kept in the home under `saves/`,
  which `/reset` leaves alone.
  """

  @parts ~w(modules hooks vendor data shell.css notes.md state.etf)
  @previous "previous"

  def list do
    case File.ls(dir()) do
      {:ok, names} -> names |> Enum.reject(&String.starts_with?(&1, ".")) |> Enum.sort()
      {:error, _} -> []
    end
  end

  def save(name) do
    cond do
      valid(name) != :ok -> valid(name)
      name == @previous -> {:error, "The name #{@previous} is taken by what the last load replaced. Choose another."}
      true -> Legion.Mind.save(name)
    end
  end

  @doc "Swaps the named save in. What it replaces is kept as the save called `previous`."
  def load(name) do
    cond do
      valid(name) != :ok -> valid(name)
      name not in list() -> {:error, "There is no save called #{name}."}
      true -> Legion.Mind.load(name)
    end
  end

  # The two below are for the mind, which stills everything first.

  @doc false
  def keep(name) do
    File.rm_rf!(path(name))
    File.mkdir_p!(path(name))
    for part <- @parts, File.exists?(here(part)), do: File.cp_r!(here(part), Path.join(path(name), part))
    :ok
  end

  # `outgoing` is a copy of the home made with keep/1 before anything was
  # unloaded. If the save cannot be copied in, the home is put back from it.
  @doc false
  def swap_in(name, outgoing) do
    put(name)
    File.rm_rf!(path(@previous))
    File.rename!(path(outgoing), path(@previous))
    :ok
  rescue
    error ->
      put(outgoing)
      {:error, "That save could not be loaded, so nothing was changed: " <> Exception.message(error)}
  end

  defp put(name) do
    for part <- @parts, do: File.rm_rf!(here(part))
    for part <- File.ls!(path(name)), part in @parts, do: File.cp_r!(Path.join(path(name), part), here(part))
  end

  defp valid(name) do
    if is_binary(name) and name =~ ~r/^[a-z0-9][a-z0-9-]{0,39}$/,
      do: :ok,
      else: {:error, "Name a save in lower-case letters, digits and hyphens, such as my-os."}
  end

  defp dir, do: Path.join(Legion.home(), "saves")
  defp path(name), do: Path.join(dir(), name)
  defp here(part), do: Path.join(Legion.home(), part)
end
