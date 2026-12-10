defmodule Legion.Turn do
  @moduledoc "One answer to one message: the model thinks, acts through tools, and repeats until it speaks."

  require Logger

  alias Legion.{Mind, Prompt, Tools}
  alias ReqLLM.{Context, Response, StreamResponse}

  @max_steps 40

  def run(context), do: step(context, 1)

  defp step(_context, count) when count > @max_steps do
    Mind.entry(:error, "I stopped after #{@max_steps} steps without finishing. Tell me how to go on.")
  end

  defp step(context, count) do
    tools = Tools.all()

    {model, reach} = Legion.Model.request()

    options =
      Keyword.merge(
        [system_prompt: Prompt.identity(), tools: tools, max_tokens: 32_000, receive_timeout: 600_000],
        reach
      )

    # ReqLLM stores the system prompt in the context it returns and will not
    # replace one that is there. Drop it so a saved conversation never pins an
    # old prompt.
    context = %{context | messages: Enum.reject(context.messages, &(&1.role == :system))}

    with {:ok, stream} <- ReqLLM.stream_text(model, context, options),
         {:ok, response} <- StreamResponse.process_stream(stream, on_result: &Mind.speak/1) do
      case Response.tool_calls(response) do
        [] ->
          if Response.text(response) in [nil, ""], do: Mind.commit(context), else: Mind.commit(response.context)

        calls ->
          context = Context.execute_and_append_tools(response.context, calls, tools)
          Mind.commit(context)
          step(context, count + 1)
      end
    else
      {:error, error} -> Mind.entry(:error, describe(error))
    end
  end

  defp describe(error) when is_exception(error), do: "The model call failed: " <> Exception.message(error)

  defp describe(error) do
    Logger.error("Legion's model call failed: " <> inspect(error))
    "The model call failed. Please try again."
  end
end
