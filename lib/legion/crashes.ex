defmodule Legion.Crashes do
  @moduledoc """
  A logger handler that turns an error mentioning one of Legion's own modules
  into an event for the mind, so that a view or process that crashes while
  nobody is talking to Legion is still heard.
  """

  def attach do
    case :logger.add_handler(__MODULE__, __MODULE__, %{level: :error}) do
      :ok -> :ok
      {:error, {:already_exist, _}} -> :ok
    end
  end

  @doc false
  def log(event, _config) do
    # The mind reports its own turns, and neither it nor the library may wait
    # on itself.
    if self() not in [Process.whereis(Legion.Mind), Process.whereis(Legion.Library)] do
      {_formatter, config} = Logger.Formatter.new(format: "$message")
      text = event |> Logger.Formatter.format(config) |> IO.chardata_to_string()
      # A whole name: `Web` must not match `Legion.Web` or `Website`.
      mentioned? = fn %{module: module} -> text =~ ~r/(?<![\w.])#{Regex.escape(inspect(module))}(?!\w)/ end
      if Enum.any?(Legion.Library.list(), mentioned?), do: Legion.Mind.wake("crash", text)
    end
  catch
    _kind, _reason -> :ok
  end
end
