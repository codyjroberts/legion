# The kernel starts with the application, pointed by config/runtime.exs at the
# scripted stand-in for Anthropic below, so the suite needs no key or network.

defmodule FakeGateway do
  @moduledoc "A gateway that lists two models, as an OpenAI-compatible one does."
  import Plug.Conn

  def init(opts), do: opts

  def call(%{request_path: "/models.json"} = conn, _opts) do
    body = Jason.encode!(%{models: FakeGateway.Catalog.models()})
    conn |> put_resp_content_type("application/json") |> send_resp(200, body)
  end

  def call(%{request_path: "/v1/models"} = conn, _opts) do
    models = [
      %{id: "openai/gpt-6.2-sol", owned_by: "chatgpt"},
      %{id: "gpt-6.2-sol", owned_by: "chatgpt"},
      %{id: "fireworks/kimi", owned_by: "fireworks"}
    ]

    body =
      Jason.encode!(%{data: models ++ [%{id: "whisper", owned_by: "openai"}, %{id: "gpt-9-new", owned_by: "chatgpt"}]})

    conn |> put_resp_content_type("application/json") |> send_resp(200, body)
  end
end

defmodule FakeGateway.Catalog do
  @moduledoc false
  def models do
    [
      %{id: "openai/gpt-6.2-sol", native_id: "gpt-6.2-sol", apis: ["openai_responses"]},
      %{id: "openai/gpt-9-new", native_id: "gpt-9-new", apis: ["openai_responses"]},
      %{id: "fireworks/kimi", apis: ["openai_chat", "openai_responses", "anthropic_messages"]},
      %{id: "whisper", apis: ["openai_transcriptions"]}
    ]
  end
end

defmodule FakeAnthropic do
  @moduledoc "Replays scripted Anthropic streaming responses and records each request."
  import Plug.Conn

  def start do
    {:ok, _} = Agent.start_link(fn -> %{script: [], requests: []} end, name: __MODULE__)
    {:ok, _} = Bandit.start_link(plug: __MODULE__, port: 4996, ip: {127, 0, 0, 1})
  end

  def script(responses), do: Agent.update(__MODULE__, &%{&1 | script: responses, requests: []})
  def requests, do: Agent.get(__MODULE__, &Enum.reverse(&1.requests))

  def init(opts), do: opts

  def call(conn, _opts) do
    {:ok, body, conn} = read_body(conn)
    request = Jason.decode!(body)

    response =
      Agent.get_and_update(__MODULE__, fn state ->
        {next, rest} =
          case state.script do
            [next | rest] -> {next, rest}
            [] -> {[text: "(script exhausted)"], []}
          end

        {next, %{state | script: rest, requests: [request | state.requests]}}
      end)

    case response do
      {:status, status} ->
        error = %{type: "error", error: %{type: "authentication_error", message: "bad key"}}

        conn
        |> put_resp_content_type("application/json")
        |> send_resp(status, Jason.encode!(error))

      blocks ->
        conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)
        Enum.reduce(events(blocks), conn, fn event, conn -> elem(chunk(conn, event), 1) end)
    end
  end

  defp events(blocks) do
    stop = if Enum.any?(blocks, &match?({:tool, _, _}, &1)), do: "tool_use", else: "end_turn"

    start =
      sse("message_start", %{
        message: %{
          id: "msg_#{System.unique_integer([:positive])}",
          type: "message",
          role: "assistant",
          model: "claude-opus-5-5",
          content: [],
          stop_reason: nil,
          usage: %{input_tokens: 1, output_tokens: 1}
        }
      })

    body =
      blocks
      |> Enum.with_index()
      |> Enum.flat_map(fn
        {{:text, text}, index} ->
          # Text arrives a few characters at a time, as it does from the API,
          # so anything that parses the stream meets tags split across chunks.
          deltas =
            for piece <- text |> String.codepoints() |> Enum.chunk_every(5) |> Enum.map(&Enum.join/1) do
              sse("content_block_delta", %{index: index, delta: %{type: "text_delta", text: piece}})
            end

          [sse("content_block_start", %{index: index, content_block: %{type: "text", text: ""}})] ++
            deltas ++ [sse("content_block_stop", %{index: index})]

        {{:tool, name, input}, index} ->
          id = "toolu_#{System.unique_integer([:positive])}"
          block = %{type: "tool_use", id: id, name: name, input: %{}}
          delta = %{type: "input_json_delta", partial_json: Jason.encode!(input)}

          [
            sse("content_block_start", %{index: index, content_block: block}),
            sse("content_block_delta", %{index: index, delta: delta}),
            sse("content_block_stop", %{index: index})
          ]
      end)

    finish = [
      sse("message_delta", %{delta: %{stop_reason: stop}, usage: %{output_tokens: 2}}),
      sse("message_stop", %{})
    ]

    [start | body] ++ finish
  end

  defp sse(type, data),
    do: "event: #{type}\ndata: #{Jason.encode!(Map.put(data, :type, type))}\n\n"
end

FakeAnthropic.start()
ExUnit.start(seed: 0)
