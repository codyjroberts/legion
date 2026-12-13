defmodule Legion.Model do
  @moduledoc """
  Which model Legion thinks with, and how it is reached. The choice is a
  ReqLLM model spec, such as `"anthropic:claude-opus-5-5"` or
  `"openai:gpt-6.2-sol"`, with any ReqLLM options to send along. It can be
  changed while Legion runs and takes effect at the next call to the model.

  The environment decides which providers Legion can reach and how; see
  `config/runtime.exs`. Legion boots with `LEGION_MODEL` if that is set, and
  otherwise chooses a model from what it can reach. A choice made while it
  runs is kept in Legion's state and outlives restarts, `/clear` and `/reset`.
  """

  alias Legion.Mind

  # What each provider needs to work well with a long conversation that Legion
  # resends in full: Anthropic caches it, and OpenAI is told not to keep a
  # copy, which a ChatGPT subscription insists on.
  @provider_options %{
    "anthropic" => [provider_options: [anthropic_prompt_cache: true, anthropic_cache_messages: true]],
    "openai" => [provider_options: [store: false]]
  }

  # The protocols a model can hold a conversation in, in order of preference.
  @conversational ["openai_chat", "openai_responses"]

  @anthropic "anthropic:claude-opus-5-5"
  @openai "gpt-6.2-sol"

  @doc "The model in use, as `%{spec: spec, options: options}`."
  def get, do: Mind.model() || %{spec: default(), options: []}

  @doc "The model Legion starts with: `LEGION_MODEL`, or one chosen at boot from what can be reached."
  def default do
    with nil <- Application.get_env(:legion, :model) do
      spec = choose(Application.get_env(:legion, :providers, %{}))
      Application.put_env(:legion, :model, spec)
      spec
    end
  end

  @doc """
  Chooses a model from the providers that can be reached: Claude Opus when
  Anthropic can be, otherwise a model from the OpenAI-compatible endpoint. A
  gateway, such as exe.dev's, is asked what it serves, so Legion works with
  whatever is behind it.
  """
  def choose(%{"anthropic" => _reach}), do: @anthropic
  def choose(%{"openai" => reach}), do: "openai:" <> pick(served(reach[:base_url]))
  def choose(_none), do: @anthropic

  @doc """
  The models Legion can be switched to: whatever the gateway it reaches
  lists, each as `%{spec: spec, from: owner}`. `spec` is what `set/2` takes,
  and `from` is who the gateway says serves it, such as `"chatgpt"` for a
  ChatGPT subscription. Empty when there is no gateway to ask.
  """
  def available do
    reach = Application.get_env(:legion, :providers, %{})["openai"] || []
    :persistent_term.erase({__MODULE__, reach[:base_url]})
    speaks = catalog(reach[:base_url])
    models = listed(reach[:base_url])
    ids = MapSet.new(models, & &1["id"])

    # A gateway may list a model twice, bare and under its maker's name, and
    # may list models that cannot hold a conversation, such as transcribers.
    for %{"id" => id} = model <- models,
        not (bare(id) != id and bare(id) in ids),
        wire(Map.get(speaks, id, @conversational)) != nil do
      %{spec: "openai:" <> id, from: model["owned_by"]}
    end
  end

  defp bare(id), do: id |> String.split("/") |> List.last()

  @doc "The model to use from those a gateway serves: the usual one if it is there, otherwise the gateway's first."
  def pick(ids), do: if(@openai in ids, do: @openai, else: List.first(ids, @openai))

  # OpenAI itself lists every model it has, in no order, so only a gateway is asked.
  # Which of OpenAI's two protocols to speak to a model, given those it takes.
  defp wire(apis), do: Enum.find(@conversational, &(&1 in apis))

  # What a gateway says each of its models speaks, if it describes them at
  # /models.json as exe.dev's does. Legion's model library knows this only for
  # models in its own catalog, and guesses wrongly for newer ones.
  defp catalog(nil), do: %{}

  defp catalog(base_url) do
    with nil <- :persistent_term.get({__MODULE__, base_url}, nil) do
      url = base_url |> URI.merge("/models.json") |> URI.to_string()

      case Req.get(url, receive_timeout: 5_000, retry: false) do
        {:ok, %{status: 200, body: %{"models" => models}}} when is_list(models) ->
          speaks =
            for %{"id" => id} = model <- models,
                name <- [id, model["native_id"]],
                is_binary(name),
                into: %{},
                do: {name, model["apis"] || []}

          :persistent_term.put({__MODULE__, base_url}, speaks)
          speaks

        {:ok, _no_catalog} ->
          :persistent_term.put({__MODULE__, base_url}, %{})
          %{}

        {:error, _unreachable} ->
          %{}
      end
    end
  end

  defp served(base_url), do: for(%{"id" => id} <- listed(base_url), do: id)

  defp listed(nil), do: []

  defp listed(base_url) do
    key = Application.get_env(:req_llm, :openai_api_key, "implicit")

    case Req.get(base_url <> "/models", auth: {:bearer, key}, receive_timeout: 5_000, retry: false) do
      {:ok, %{status: 200, body: %{"data" => models}}} when is_list(models) -> Enum.filter(models, &is_map/1)
      _unreachable -> []
    end
  end

  @doc """
  Switches to another model. `options` are ReqLLM options laid over the
  provider's own, for example `base_url:` or `provider_options:`. Returns
  `{:error, text}` for a spec ReqLLM does not know.
  """
  def set(spec, options \\ []) when is_binary(spec) and is_list(options) do
    case ReqLLM.model(spec) do
      {:ok, _model} -> Mind.put_model(%{spec: spec, options: options})
      {:error, error} when is_exception(error) -> {:error, Exception.message(error)}
      {:error, error} -> {:error, inspect(error)}
    end
  end

  @doc "Goes back to the model Legion was started with."
  def reset, do: Mind.put_model(nil)

  @doc "The spec and the options for one call to the model."
  def request do
    %{spec: spec, options: options} = get()
    provider = spec |> String.split(":", parts: 2) |> hd()
    reach = Map.get(Application.get_env(:legion, :providers, %{}), provider, [])

    options = @provider_options |> Map.get(provider, []) |> merge(reach) |> merge(options)
    {speaking(provider, spec, options[:base_url]), options}
  end

  # The spec, or for a model behind a gateway that says what it speaks, the
  # model with that written on it, so that the right endpoint is called.
  defp speaking("openai", "openai:" <> id = spec, base_url) do
    with apis when is_list(apis) <- catalog(base_url)[id],
         protocol when is_binary(protocol) <- wire(apis),
         {:ok, model} <- ReqLLM.model(spec) do
      %{model | extra: Map.put(model.extra || %{}, :wire, %{protocol: protocol})}
    else
      _unknown -> spec
    end
  end

  defp speaking(_provider, spec, _base_url), do: spec

  defp merge(under, over) do
    Keyword.merge(under, over, fn
      :provider_options, a, b -> Keyword.merge(a, b)
      _key, _a, b -> b
    end)
  end
end
