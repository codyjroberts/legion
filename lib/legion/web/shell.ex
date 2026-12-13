defmodule Legion.Web.Shell do
  @moduledoc """
  The page. It opens as one input in the middle of nothing. The conversation
  grows above it, and views that Legion builds take the stage beside it.
  """
  use Phoenix.LiveView

  alias Legion.Mind
  alias Phoenix.LiveView.JS

  # What the composer offers when the person types a slash: the command, the
  # argument it needs, and what it does. `handle_event("say", ...)` runs them.
  @commands [
    {"/model", nil, "Show the model. /model PROVIDER:MODEL switches, /model default goes back"},
    {"/upgrade", nil, "Get the latest version and load it without a restart"},
    {"/save", "NAME", "Keep a whole copy of this Legion"},
    {"/load", "NAME", "Bring a saved Legion back"},
    {"/saves", nil, "List what is saved"},
    {"/clear", nil, "Forget the conversation and keep everything built"},
    {"/reset", nil, "Wipe everything back to a blank canvas"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Legion.PubSub, "legion")
    snapshot = Mind.snapshot()

    # Behind the exe.dev proxy a signed-in person arrives with their address
    # in a header. An operator talks to Legion; a visitor only sees its views.
    # Exactly one such header counts: a second would mean a client sent its
    # own alongside the proxy's.
    email =
      case for {"x-exedev-email", value} <- get_connect_info(socket, :x_headers) || [], do: value do
        [email] -> email
        _none_or_several -> nil
      end

    operator = Legion.operator?(email)
    entries = if operator, do: snapshot.entries, else: []

    {:ok,
     socket
     |> assign(operator: operator, email: email)
     |> assign(views: snapshot.views, busy: snapshot.busy, talked: entries != [], doing: nil, notice: nil)
     |> assign(queued: if(operator, do: snapshot.queued, else: []))
     |> attachments(operator)
     |> stream(:entries, entries)}
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, commands: @commands)

    ~H"""
    <main
      id="shell"
      class={[
        "shell",
        !@talked && !staged?(assigns) && "is-blank",
        !@operator && "is-visitor",
        @operator && @busy && "is-busy",
        staged?(assigns) && "has-views"
      ]}
    >
      <div class="aura" aria-hidden="true"></div>

      <section :if={staged?(assigns)} id="stage" class="stage" aria-label="What Legion has built">
        <article
          :for={view <- @views}
          id={"view-" <> slug(view.module)}
          class={["view", if(view.building, do: "is-building")]}
          aria-label={view.title}
        >
          <%!-- Mounted only once connected: a view that fails to mount then takes
               down itself, never the page load. --%>
          <div class="view-body">
            {if connected?(@socket),
              do:
                live_render(@socket, view.module,
                  id: "lv-#{slug(view.module)}-#{view.rev}",
                  session: %{"operator" => @operator, "email" => @email}
                )}
          </div>
        </article>
      </section>

      <a :if={!@operator} class="door" href="/__exe.dev/login?redirect=/">sign in</a>

      <section :if={@operator} class="talk" aria-label="Conversation">
        <%!-- What is on the page is named here, so that the stage holds nothing
             but what Legion built. --%>
        <ul :if={@views != []} class="shown" aria-label="On the page">
          <li :for={view <- @views} class={if(view.building, do: "is-building")}>
            <span>{view.title}</span>
            <span :if={view.building} class="building">building</span>
            <button type="button" phx-click="hide" phx-value-module={inspect(view.module)} aria-label={"Close " <> view.title}>
              ×
            </button>
          </li>
        </ul>
        <ol id="log" class="log" phx-update="stream" phx-hook="Log" aria-live="polite">
          <li
            :for={{id, entry} <- @streams.entries}
            id={id}
            class={["entry", "is-#{entry.role}", entry.status && "is-#{entry.status}"]}
          >{entry.text}</li>
        </ol>
        <%!-- Said while Legion was working, and sent when it has finished. --%>
        <ol :if={@queued != []} class="queued" aria-label="Waiting for Legion to finish">
          <li :for={text <- @queued}>{text}</li>
        </ol>

        <%!-- Images pasted or dropped on the composer, sent with the next message. --%>
        <ul :if={@uploads.image.entries != []} class="attached" aria-label="Images to send">
          <li :for={entry <- @uploads.image.entries} class={if(!entry.valid?, do: "is-refused")}>
            <.live_img_preview entry={entry} alt={entry.client_name} />
            <span :for={error <- upload_errors(@uploads.image, entry) ++ upload_errors(@uploads.image)}>
              {refusal(error)}
            </span>
            <button type="button" phx-click="detach" phx-value-ref={entry.ref} aria-label={"Remove " <> entry.client_name}>
              ×
            </button>
          </li>
        </ul>

        <form
          id="composer"
          class="composer"
          phx-submit="say"
          phx-change="typed"
          phx-hook="Composer"
          phx-drop-target={@uploads.image.ref}
        >
          <input
            type="text"
            name="text"
            autocomplete="off"
            autofocus
            role="combobox"
            phx-mounted={JS.ignore_attributes(["aria-expanded", "aria-activedescendant"])}
            aria-label="Talk to Legion"
            aria-autocomplete="list"
            aria-controls="commands"
            aria-expanded="false"
            placeholder={if @talked or staged?(assigns), do: "Tell Legion what to change", else: "What should I become?"}
          />
          <.live_file_input upload={@uploads.image} />
          <%!-- The page shows and filters this list while a command is being
               typed, so LiveView leaves it alone. --%>
          <ul id="commands" class="commands" role="listbox" aria-label="Commands" phx-update="ignore" hidden>
            <li
              :for={{command, argument, about} <- @commands}
              id={"command-" <> String.trim_leading(command, "/")}
              role="option"
              data-command={command}
              data-argument={argument}
            >
              <code>{command}</code>
              <var :if={argument}>{argument}</var>
              <span>{about}</span>
            </li>
          </ul>
        </form>

        <p class="hint" role="status">{hint(assigns)}</p>
        <div class="rest"></div>
      </section>
    </main>
    """
  end

  defp hint(%{notice: notice}) when is_binary(notice), do: notice
  defp hint(%{busy: true, doing: doing}), do: "#{doing || "thinking"} · esc to stop"
  defp hint(_assigns), do: "/ for commands · paste or drop an image"

  defp refusal(:too_large), do: "too large"
  defp refusal(:not_accepted), do: "not an image I can read"
  defp refusal(:too_many_files), do: "four at most"
  defp refusal(_error), do: "did not arrive"

  # Only an operator may send images, so only an operator's socket takes them.
  defp attachments(socket, false), do: socket

  defp attachments(socket, true) do
    allow_upload(socket, :image,
      accept: ~w(.png .jpg .jpeg .gif .webp),
      max_entries: 4,
      max_file_size: 3_500_000,
      auto_upload: true
    )
  end

  defp staged?(assigns), do: assigns.views != []

  # /model shows the model, /model SPEC switches to it, /model default goes back.
  defp model([]), do: {:notice, "Thinking with " <> Legion.Model.get().spec <> "."}

  defp model(["default"]) do
    Legion.Model.reset()
    model([])
  end

  defp model([spec]) do
    case Legion.Model.set(spec) do
      :ok -> model([])
      {:error, why} -> {:notice, "I do not know that model: " <> why}
    end
  end

  defp model(_words), do: {:notice, "Use /model, /model PROVIDER:MODEL or /model default."}

  defp saves do
    case Legion.Saves.list() do
      [] -> {:notice, "Nothing is saved yet. Use /save NAME."}
      names -> {:notice, "Saved: " <> Enum.join(names, ", ") <> ". Use /load NAME."}
    end
  end

  defp saved(name, :ok), do: {:notice, "Saved as #{name}. /load #{name} brings this Legion back."}
  defp saved(_name, {:error, why}) when is_binary(why), do: {:notice, why}
  defp saved(_name, error), do: error

  defp slug(module), do: module |> inspect() |> String.replace(".", "-")

  # Only an operator's events count. A visitor's socket could still send them.
  @impl true
  def handle_event(_event, _params, %{assigns: %{operator: false}} = socket), do: {:noreply, socket}

  def handle_event("say", %{"text" => text}, socket) do
    result =
      case String.trim(text) do
        "/clear" ->
          Mind.clear()

        "/reset" ->
          Mind.reset()

        "/upgrade" ->
          Legion.Upgrade.start()

        "/model" <> rest ->
          model(String.split(rest))

        "/saves" ->
          saves()

        "/save " <> name ->
          saved(String.trim(name), Legion.Saves.save(String.trim(name)))

        "/load " <> name ->
          with {:error, why} when is_binary(why) <- Legion.Saves.load(String.trim(name)), do: {:notice, why}

        text ->
          say(socket, text)
      end

    case result do
      :ok -> {:noreply, socket |> assign(notice: nil) |> push_event("composer:clear", %{})}
      :ignore -> {:noreply, socket}
      {:hold, text} -> {:noreply, assign(socket, notice: text)}
      {:error, :busy} -> {:noreply, assign(socket, notice: "That has to wait until I finish. Press esc to stop me.")}
      {:notice, text} -> {:noreply, socket |> assign(notice: text) |> push_event("composer:clear", %{})}
      {:error, :running} -> {:noreply, assign(socket, notice: "An upgrade is already running.")}
      {:error, :off} -> {:noreply, assign(socket, notice: "Model access is off, so I cannot answer.")}
    end
  end

  # LiveView takes an upload only from a form that reports its changes.
  def handle_event("typed", _params, socket), do: {:noreply, socket}

  def handle_event("detach", %{"ref" => ref}, socket), do: {:noreply, cancel_upload(socket, :image, ref)}

  def handle_event("stop", _params, socket) do
    Mind.stop()
    {:noreply, socket}
  end

  def handle_event("hook_result", %{"name" => name, "error" => error}, socket) do
    Phoenix.PubSub.broadcast(Legion.PubSub, "legion:client", {:hook_result, name, error})
    {:noreply, socket}
  end

  def handle_event("browser_error", %{"message" => message}, socket) do
    Mind.browser_error(message)
    {:noreply, socket}
  end

  def handle_event("hide", %{"module" => name}, socket) do
    with %{module: module} <- Enum.find(socket.assigns.views, &(inspect(&1.module) == name)), do: Mind.hide(module)
    {:noreply, socket}
  end

  # A message goes with whatever images are attached, or waits for them.
  defp say(socket, text) do
    case uploaded_entries(socket, :image) do
      {[], []} when text == "" -> :ignore
      {_arrived, []} -> if Mind.model_access?(), do: Mind.say(text, images(socket)), else: {:error, :off}
      {_arrived, _others} -> {:hold, "An image has not arrived or cannot be sent. Wait a moment, or remove it."}
    end
  end

  defp images(socket), do: consume_uploaded_entries(socket, :image, &keep/2)

  # An image is kept in Legion's data, where the code it writes can reach it.
  defp keep(%{path: path}, entry) do
    name = "#{System.os_time(:millisecond)}-#{entry.uuid}#{Path.extname(entry.client_name)}"
    kept = Path.join([Legion.data_dir(), "uploads", name])
    File.mkdir_p!(Path.dirname(kept))
    File.cp!(path, kept)
    {:ok, %{path: kept, type: MIME.from_path(kept)}}
  end

  @impl true
  def handle_info({:legion, {:entry, _entry}}, %{assigns: %{operator: false}} = socket), do: {:noreply, socket}

  def handle_info({:legion, {:entry, entry}}, socket) do
    doing = if entry.role == :step and entry.status == :running, do: entry.text, else: socket.assigns.doing
    {:noreply, socket |> assign(talked: true, doing: doing) |> stream_insert(:entries, entry)}
  end

  def handle_info({:legion, {:queued, _texts}}, %{assigns: %{operator: false}} = socket), do: {:noreply, socket}
  def handle_info({:legion, {:queued, texts}}, socket), do: {:noreply, assign(socket, queued: texts)}

  def handle_info({:legion, {:views, views}}, socket), do: {:noreply, assign(socket, views: views)}

  def handle_info({:legion, {:hook, name, source}}, socket),
    do: {:noreply, push_event(socket, "legion:hook", %{name: name, source: source})}

  def handle_info({:legion, {:style, css}}, socket), do: {:noreply, push_event(socket, "legion:style", %{css: css})}
  def handle_info({:legion, :busy}, socket), do: {:noreply, assign(socket, busy: true, doing: nil)}
  def handle_info({:legion, :idle}, socket), do: {:noreply, assign(socket, busy: false, doing: nil, notice: nil)}

  # A loaded save may differ in everything, hooks and styling included.
  def handle_info({:legion, :reload}, socket), do: {:noreply, redirect(socket, to: "/")}

  def handle_info({:legion, :cleared}, socket) do
    {:noreply, socket |> assign(talked: false, queued: []) |> stream(:entries, [], reset: true)}
  end
end
