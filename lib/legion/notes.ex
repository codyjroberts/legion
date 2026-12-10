defmodule Legion.Notes do
  @moduledoc """
  What Legion has chosen to remember: one short text file in its home, written
  by the model and sent back to it with every message. It outlasts the
  conversation, so a lesson learned once is not learned again after `/clear`.
  """

  # Every message carries the notes, so they must stay cheap.
  @limit 4_000

  def read do
    case File.read(path()) do
      {:ok, notes} -> notes
      {:error, _} -> ""
    end
  end

  @doc "Replaces the notes whole, so that the model can prune as well as add."
  def write(notes) do
    notes = String.trim(notes)

    if String.length(notes) > @limit do
      {:error, "The notes may be #{@limit} characters at most and these are #{String.length(notes)}. Condense them."}
    else
      File.mkdir_p!(Legion.home())
      File.write!(path(), notes)
    end
  end

  def reset do
    File.rm(path())
    :ok
  end

  defp path, do: Path.join(Legion.home(), "notes.md")
end
