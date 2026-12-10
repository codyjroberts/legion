defmodule Legion.Tools do
  @moduledoc "The few things the kernel lets the model do to the running system."

  alias Legion.{Library, Mind}

  @eval_timeout 60_000
  @exercise_timeout 10_000

  defp specs do
    [
      {"define_module", &define_module/1,
       "Compile one Elixir module into the running VM and add it to the library. " <>
         "Send the complete source of exactly one top-level defmodule. " <>
         "Sending an existing module's name replaces it in place.",
       %{"source" => "Complete Elixir source for one module."}},
      {"eval", &eval/1,
       "Evaluate an Elixir expression in the running VM and get the inspected result. " <>
         "Use it to test what was built and to inspect or repair state.", %{"code" => "Elixir code to evaluate."}},
      {"read_module", &read_module/1, "Read the current source of a module in the library.",
       %{"module" => "Module name, such as Notes.Store."}},
      {"delete_module", &delete_module/1,
       "Remove a module from the VM and the library. Also takes its view off the page " <>
         "and stops its supervised process.", %{"module" => "Module name."}},
      {"supervise", &supervise/1,
       "Start a module that defines child_spec/1 (a GenServer or Agent) under Legion's " <>
         "supervisor. It restarts after a crash and starts again when Legion restarts.", %{"module" => "Module name."}},
      {"show_view", &show_view/1,
       "Put a LiveView module from the library on the page, or refresh it if it is " <>
         "already there. The view is exercised first and refused if it fails.",
       %{"module" => "LiveView module name.", "title" => "Short title shown above the view."}},
      {"hide_view", &hide_view/1, "Take a view off the page. The module stays in the library.",
       %{"module" => "LiveView module name."}},
      {"define_hook", &define_hook/1,
       "Define or replace a client-side LiveView hook. It is installed in the open page at once, " <>
         "the page reports whether the JavaScript parsed, and the views are remounted to pick it up.",
       %{
         "name" => "CamelCase hook name, used as phx-hook=\"Name\".",
         "source" => "One JavaScript object literal: { mounted() { ... }, destroyed() { ... } }"
       }},
      {"style_shell", &style_shell/1,
       "Replace the added stylesheet for the shell, the page around the views. " <>
         "Send the whole stylesheet; an empty string restores the default look.",
       %{"css" => "Complete CSS, with no style tags."}},
      {"read_client", &read_client/1, "Read the source of a client hook, or the added shell stylesheet.",
       %{"name" => "A hook name, or shell.css."}},
      {"remember", &remember/1,
       "Replace the notes, which <legion_state> shows with every message and which " <>
         "outlast the conversation. Send the whole text: what is left out is forgotten.",
       %{"notes" => "The complete notes, at most 4000 characters."}}
    ]
  end

  def all do
    for {name, fun, description, params} <- specs() do
      ReqLLM.tool(
        name: name,
        description: description,
        parameter_schema: %{
          "type" => "object",
          "properties" => Map.new(params, fn {key, doc} -> {key, %{"type" => "string", "description" => doc}} end),
          "required" => Map.keys(params)
        },
        callback: fn args -> traced(name, fun, args) end
      )
    end
  end

  # Each call shows on the page as a step that settles when it finishes.
  defp traced(name, fun, args) do
    id = Mind.entry(:step, label(name, args), :running)

    result =
      try do
        fun.(args)
      rescue
        error -> {:error, Exception.message(error)}
      end

    Mind.update(id, status: elem(result, 0))
    result
  end

  defp label("define_module", %{"source" => source}) do
    case Library.parse(source) do
      {:ok, module, _doc} -> "define #{inspect(module)}"
      {:error, _reason} -> "define a module"
    end
  end

  defp label("eval", %{"code" => code}) do
    line = code |> String.trim() |> String.split("\n") |> hd()
    "eval " <> if(String.length(line) > 64, do: String.slice(line, 0, 64) <> "…", else: line)
  end

  defp label("show_view", %{"title" => title}), do: "show #{title}"
  defp label("define_hook", %{"name" => name}), do: "define hook #{name}"
  defp label("read_client", %{"name" => name}), do: "read #{name}"
  defp label(name, %{"module" => module}), do: "#{String.replace(name, "_", " ")} #{module}"
  defp label(name, _args), do: String.replace(name, "_", " ")

  def define_module(%{"source" => source}) do
    with {:ok, %{module: module, doc: doc, exports: exports, warnings: warnings}} <- Library.define(source) do
      Mind.touched(module)

      {:ok,
       String.trim("""
       Compiled #{inspect(module)}. Exports: #{Enum.join(exports, ", ")}.
       #{if doc == "", do: "It has no @moduledoc, so nothing will say what it is for later. Add one."}
       #{warnings}
       #{failing()}
       """)}
    end
  end

  defp failing do
    case Legion.Checks.run() do
      [] -> ""
      lines -> "Checks failing now:\n" <> Enum.join(lines, "\n")
    end
  end

  def eval(%{"code" => code}) do
    Legion.attempt(
      fn ->
        {value, _binding} = Code.eval_string(code)
        {:ok, inspect(value, pretty: true, limit: 200, printable_limit: 4_000)}
      end,
      @eval_timeout
    )
  end

  def read_module(%{"module" => name}), do: Library.read(name)

  def delete_module(%{"module" => name}) do
    with {:ok, module} <- Library.resolve(name) do
      Mind.forget(module)
      Library.delete(name)
      {:ok, "Deleted #{name}."}
    end
  end

  def supervise(%{"module" => name}) do
    with {:ok, module} <- Library.resolve(name),
         :ok <- Mind.supervise(module) do
      {:ok, "#{name} is running under supervision."}
    end
  end

  def show_view(%{"module" => name, "title" => title}) do
    with {:ok, module} <- Library.resolve(name),
         :ok <- exercise(module) do
      Mind.show(module, title)
      {:ok, "#{name} is on the page as \"#{title}\"."}
    end
  end

  def hide_view(%{"module" => name}) do
    with {:ok, module} <- Library.resolve(name) do
      Mind.hide(module)
      {:ok, "#{name} is off the page."}
    end
  end

  @page_timeout 2_000

  def define_hook(%{"name" => name, "source" => source}) do
    with :ok <- Legion.Client.put_hook(name, source) do
      # The server cannot parse JavaScript, so ask an open page to.
      Phoenix.PubSub.subscribe(Legion.PubSub, "legion:client")
      Mind.broadcast({:hook, name, source})

      result =
        receive do
          {:hook_result, ^name, nil} -> {:ok, "Hook #{name} is installed and the views were remounted."}
          {:hook_result, ^name, error} -> {:error, "The browser rejected hook #{name}: #{error}"}
        after
          @page_timeout -> {:ok, "Hook #{name} is saved. No page is open, so its JavaScript is unchecked."}
        end

      Phoenix.PubSub.unsubscribe(Legion.PubSub, "legion:client")
      Mind.remount()
      result
    end
  end

  def style_shell(%{"css" => css}) do
    with :ok <- Legion.Client.put_style(css) do
      Mind.broadcast({:style, css})
      {:ok, "The shell stylesheet is replaced."}
    end
  end

  def read_client(%{"name" => "shell.css"}), do: {:ok, Legion.Client.style()}

  def read_client(%{"name" => name}) do
    case Legion.Client.hooks() do
      %{^name => source} -> {:ok, source}
      _ -> {:error, "There is no hook named #{name}."}
    end
  end

  def remember(%{"notes" => notes}) do
    with :ok <- Legion.Notes.write(notes), do: {:ok, "The notes are saved."}
  end

  # Mount and render the view once, away from the page, so the model hears
  # about a broken view at once. It runs the disconnected mount only, so it is
  # quick feedback and not a guarantee.
  defp exercise(module) do
    if function_exported?(module, :__live__, 0) do
      result =
        Legion.attempt(
          fn ->
            socket = %Phoenix.LiveView.Socket{
              endpoint: Legion.Web.Endpoint,
              private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}, connect_params: %{}, live_temp: %{}}
            }

            socket =
              if function_exported?(module, :mount, 3) do
                module.mount(:not_mounted_at_router, %{"operator" => true, "email" => nil}, socket) |> elem(1)
              else
                socket
              end

            # Evaluate the template's expressions. Turning it into HTML would
            # reject live components, which only a real mount can render.
            module.render(Map.put(socket.assigns, :socket, socket)).dynamic.(false)
            {:ok, ""}
          end,
          @exercise_timeout
        )

      case result do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, "The view failed its exercise: " <> reason}
      end
    else
      {:error, "#{inspect(module)} is not a LiveView. It needs `use Phoenix.LiveView`."}
    end
  end
end
