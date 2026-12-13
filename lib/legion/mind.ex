defmodule Legion.Mind do
  @moduledoc """
  The stable process at the centre: the conversation, what is on the page, and
  which generated processes are kept alive. It checkpoints to disk and comes
  back as it was.
  """
  use GenServer
  require Logger

  alias ReqLLM.Context
  alias ReqLLM.Message.ContentPart

  @topic "legion"
  @events 10

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Says something to Legion, with any images that go with it. Each image is a
  map with the `:path` of a file and its media `:type`. While a turn is running
  what is said waits, and is sent when the turn ends.
  """
  def say(text, images \\ []), do: GenServer.call(__MODULE__, {:say, text, images})
  def stop, do: GenServer.call(__MODULE__, :stop)

  @doc "The model chosen while running, or nil for the one Legion booted with. See `Legion.Model`."
  def model, do: GenServer.call(__MODULE__, :model)
  def put_model(model), do: GenServer.call(__MODULE__, {:put_model, model})

  @doc "Whether Legion may call the model at all."
  def model_access?, do: GenServer.call(__MODULE__, :model_access?)

  @doc """
  Turns the model off or on. While it is off nothing reaches the model, from
  the composer or from generated code, and a turn in progress is stopped. The
  setting survives restarts, `/clear` and `/reset`.
  """
  def set_model_access(on?) when is_boolean(on?), do: GenServer.call(__MODULE__, {:set_model_access, on?})
  def snapshot, do: GenServer.call(__MODULE__, :snapshot)
  def clear, do: GenServer.call(__MODULE__, :clear)
  def reset, do: GenServer.call(__MODULE__, :reset, 30_000)

  def entry(role, text, status \\ nil), do: GenServer.call(__MODULE__, {:entry, role, text, status})
  def update(id, changes), do: GenServer.cast(__MODULE__, {:update, id, Map.new(changes)})
  # A turn names itself when it speaks or commits, so that the mind can tell
  # the turn it is running from one it has stopped.
  def speak(text), do: GenServer.cast(__MODULE__, {:speak, self(), text})
  def commit(context), do: GenServer.cast(__MODULE__, {:commit, self(), context})

  def show(module, title), do: GenServer.call(__MODULE__, {:show, module, title})
  def hide(module), do: GenServer.call(__MODULE__, {:hide, module})
  def touched(module), do: GenServer.cast(__MODULE__, {:touched, module})
  def remount, do: GenServer.cast(__MODULE__, {:touched, :all})
  def browser_error(message), do: wake("browser", message)

  @doc """
  Tells Legion that something happened which it should look at: a job failed,
  a process gave up, a message arrived. If nobody is talking to it and the
  day's allowance is not spent, it starts a turn of its own to deal with it.
  Otherwise the event waits for the next message.
  """
  def wake(source, text), do: GenServer.cast(__MODULE__, {:wake, to_string(source), to_string(text)})

  @doc """
  Starts a turn with a message from the kernel, for something the person asked
  for and is waiting to hear about. `shown` is what the conversation shows.
  Returns `{:error, :busy}` during a turn and `{:error, :off}` when the model
  is switched off, having done nothing.
  """
  def brief(shown, text), do: GenServer.call(__MODULE__, {:brief, shown, text})

  @doc "How many turns a day Legion may start by itself. Nil means the configured default, 0 none."
  def wake_allowance, do: GenServer.call(__MODULE__, :wake_allowance)

  def set_wake_allowance(count) when is_nil(count) or (is_integer(count) and count >= 0),
    do: GenServer.call(__MODULE__, {:set_wake_allowance, count})

  @doc false
  def save(name), do: GenServer.call(__MODULE__, {:save, name}, 60_000)
  @doc false
  def load(name), do: GenServer.call(__MODULE__, {:load, name}, 120_000)
  def broadcast(message), do: Phoenix.PubSub.broadcast(Legion.PubSub, @topic, {:legion, message})
  @doc "Starts a generated process in the caller, so a slow init cannot block the mind."
  def supervise(module) do
    with :ok <- start_proc(module), do: GenServer.call(__MODULE__, {:supervised, module})
  end

  def forget(module), do: GenServer.call(__MODULE__, {:forget, module})

  @impl true
  def init(nil) do
    # Exits are trapped so that terminate/2 runs on an orderly shutdown.
    Process.flag(:trap_exit, true)
    Legion.Crashes.attach()
    state = load()
    Enum.each(state.procs, &start_proc/1)
    {:ok, state}
  end

  # An orderly shutdown saves the conversation as it stands, so what was said
  # just before a restart is still there afterwards.
  @impl true
  def terminate(_reason, state), do: persist(state)

  @impl true
  def handle_call({:say, _text, _images}, _from, %{model_access: false} = state), do: {:reply, {:error, :off}, state}

  # What is said during a turn waits for the turn to end.
  def handle_call({:say, text, images}, _from, %{task: %Task{}} = state),
    do: {:reply, :ok, put_queue(state, state.queue ++ [{text, images}])}

  def handle_call(:model_access?, _from, state), do: {:reply, state.model_access, state}
  def handle_call(:model, _from, state), do: {:reply, state.model, state}
  def handle_call({:put_model, model}, _from, state), do: {:reply, :ok, persist(%{state | model: model})}

  def handle_call({:set_model_access, on?}, _from, state) do
    state =
      if not on? and state.task,
        do: state |> halt() |> put_queue([]) |> add_entry(:error, "Stopped: model access was turned off.") |> rest(),
        else: state

    broadcast({:model_access, on?})
    {:reply, :ok, persist(%{state | model_access: on?})}
  end

  def handle_call({:say, text, images}, _from, state),
    do: {:reply, :ok, begin(state, :user, shown(text, images), text, images)}

  def handle_call({:brief, _shown, _text}, _from, %{model_access: false} = state), do: {:reply, {:error, :off}, state}
  def handle_call({:brief, _shown, _text}, _from, %{task: %Task{}} = state), do: {:reply, {:error, :busy}, state}
  def handle_call({:brief, shown, text}, _from, state), do: {:reply, :ok, begin(state, :event, shown, text)}

  def handle_call(:wake_allowance, _from, state), do: {:reply, allowance(state), state}

  def handle_call({:set_wake_allowance, count}, _from, state),
    do: {:reply, :ok, persist(%{state | wake_allowance: count})}

  def handle_call({action, _name}, _from, %{task: %Task{}} = state) when action in [:save, :load],
    do: {:reply, {:error, :busy}, state}

  def handle_call({:save, name}, _from, state) do
    persist(state)
    {:reply, Legion.Saves.keep(name), state}
  end

  # Everything is stilled, the files are swapped, and the mind comes back from
  # them as it does at boot. The switches that belong to the person stay.
  def handle_call({:load, name}, _from, state) do
    persist(state)

    for {_, pid, _, _} <- DynamicSupervisor.which_children(Legion.Hive),
        is_pid(pid),
        do: DynamicSupervisor.terminate_child(Legion.Hive, pid)

    broadcast({:views, []})
    Legion.Saves.keep(".outgoing")
    Legion.Library.reset()
    result = Legion.Saves.swap_in(name, ".outgoing")
    Legion.Library.restore()
    state = persist(Map.merge(load(), kept(state)))
    Enum.each(state.procs, &start_proc/1)
    Legion.History.record("load " <> name)
    broadcast(:reload)
    {:reply, result, state}
  end

  # Stopping ends the turn and whatever it started. Anything said meanwhile
  # was meant to follow it, so that goes to the model next.
  def handle_call(:stop, _from, %{task: %Task{}} = state) do
    {:reply, :ok, state |> halt() |> add_entry(:error, "Stopped.") |> rest() |> continue()}
  end

  def handle_call(:stop, _from, state), do: {:reply, :ok, state}

  def handle_call(:snapshot, _from, state) do
    {:reply, snapshot(state), state}
  end

  def handle_call(:clear, _from, state) do
    state = state |> halt() |> put_queue([])
    broadcast(:cleared)
    {:reply, :ok, rest(%{state | context: Context.new(), entries: []})}
  end

  def handle_call(:reset, _from, state) do
    halt(state)
    Enum.each(state.procs, &stop_proc/1)
    Legion.Library.reset()
    Legion.Client.reset()
    Legion.Notes.reset()
    broadcast({:style, ""})
    state = persist(Map.merge(blank(), kept(state)))
    Legion.History.record("reset")
    broadcast(:cleared)
    broadcast({:views, []})
    broadcast(:idle)
    {:reply, :ok, state}
  end

  def handle_call({:entry, role, text, status}, _from, state) do
    state = add_entry(state, role, text, status)
    {:reply, state.next_id - 1, state}
  end

  # A view that first appears during a turn is marked as being built until the
  # turn ends, so the person can tell work in progress from the finished thing.
  # A view that was already there just refreshes: it is not unfinished.
  def handle_call({:show, module, title}, _from, state) do
    building = state.task != nil

    views =
      case Enum.find_index(state.views, &(&1.module == module)) do
        nil -> state.views ++ [%{module: module, title: title, rev: 0, building: building}]
        index -> List.update_at(state.views, index, &%{&1 | title: title, rev: &1.rev + 1})
      end

    {:reply, :ok, put_views(state, views)}
  end

  def handle_call({:hide, module}, _from, state) do
    {:reply, :ok, put_views(state, Enum.reject(state.views, &(&1.module == module)))}
  end

  def handle_call({:supervised, module}, _from, state) do
    {:reply, :ok, persist(%{state | procs: Enum.uniq(state.procs ++ [module])})}
  end

  def handle_call({:forget, module}, _from, state) do
    stop_proc(module)
    handle_call({:hide, module}, nil, %{state | procs: List.delete(state.procs, module)})
  end

  @impl true
  def handle_cast({:update, id, changes}, state), do: {:noreply, change_entry(state, id, &Map.merge(&1, changes))}

  # The model's words stream into one entry until something else is said or
  # done.
  def handle_cast({:speak, turn, text}, %{task: %Task{pid: turn}} = state) do
    speech = state.speaking || %{id: nil, raw: ""}
    raw = speech.raw <> text
    said = String.trim(raw)

    {state, id} =
      cond do
        said == "" -> {state, nil}
        speech.id -> {change_entry(state, speech.id, &%{&1 | text: said}), speech.id}
        true -> {add_entry(state, :legion, said), state.next_id}
      end

    {:noreply, %{state | speaking: %{id: id, raw: raw}}}
  end

  # Only the running turn may move the conversation on. Words or a commit
  # that were already on their way when a turn was stopped must not undo a
  # clear or a reset, or land in the turn that follows.
  def handle_cast({:commit, turn, context}, %{task: %Task{pid: turn}} = state),
    do: {:noreply, persist(%{state | context: context, speaking: nil})}

  def handle_cast({stale, _turn, _payload}, state) when stale in [:speak, :commit], do: {:noreply, state}

  # A redefined view is given a new revision so the page mounts it afresh.
  def handle_cast({:touched, module}, state) do
    views = Enum.map(state.views, &if(module in [&1.module, :all], do: %{&1 | rev: &1.rev + 1}, else: &1))

    {:noreply, if(views == state.views, do: state, else: put_views(state, views))}
  end

  # Events are kept for the model's next message. One that arrives while
  # nobody is talking may start a turn, after a pause that lets a burst gather.
  # One that arrives during a turn never does, so that a turn cannot wake itself.
  def handle_cast({:wake, source, text}, state) do
    event = "[#{source}] " <> String.slice(text, 0, 500)
    state = %{state | events: Enum.take(Enum.uniq(state.events ++ [event]), -@events)}

    if state.task == nil and state.wake_timer == nil,
      do:
        {:noreply,
         %{state | wake_timer: Process.send_after(self(), :wake, Application.get_env(:legion, :wake_delay, 5_000))}},
      else: {:noreply, state}
  end

  @impl true
  def handle_info({ref, _result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, state |> rest() |> continue()}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{task: %Task{ref: ref}} = state) do
    # The person gets a plain sentence; the detail belongs in the log.
    Logger.error("Legion's turn crashed: " <> Exception.format_exit(reason))
    state = add_entry(state, :error, "I lost my train of thought. Please say that again.")
    {:noreply, state |> rest() |> continue()}
  end

  @woken """
  This message is from the kernel, not from the person. Nobody is talking to
  Legion. The kernel started this turn because of the events listed below.
  Follow TURNS THE KERNEL STARTS.
  """

  def handle_info(:wake, state), do: {:noreply, woken(%{state | wake_timer: nil})}

  def handle_info(_message, state), do: {:noreply, state}

  defp woken(%{task: nil, model_access: true, events: [_ | _]} = state) do
    today = Date.utc_today()
    used = with {^today, count} <- state.wakes, do: count, else: (_ -> 0)

    if used < allowance(state) do
      sources = state.events |> Enum.map(&(&1 |> String.split("]") |> hd() |> String.trim_leading("["))) |> Enum.uniq()
      begin(%{state | wakes: {today, used + 1}}, :event, "Woken by #{Enum.join(sources, ", ")}.", @woken)
    else
      state
    end
  end

  defp woken(state), do: state

  # Each message carries the library as it stands, so the model always knows
  # what it already is without the cached prompt having to change.
  defp begin(state, role, shown, text, images \\ []) do
    if state.wake_timer, do: Process.cancel_timer(state.wake_timer)
    state = add_entry(%{state | wake_timer: nil}, role, shown)
    kept = Enum.map_join(images, &"\n\n[Image attached, kept at #{&1.path}]")
    text = String.trim(text <> kept) <> "\n\n" <> Legion.Prompt.state(state)
    pictures = for image <- images, {:ok, data} <- [File.read(image.path)], do: ContentPart.image(data, image.type)

    {earlier, message} =
      if pictures == [],
        do: {state.context, Context.user(text)},
        else: {without_images(state.context), Context.user([ContentPart.text(text) | pictures])}

    context = Context.append(earlier, message)
    task = Task.Supervisor.async_nolink(Legion.Tasks, fn -> Legion.Turn.run(context) end)
    broadcast(:busy)
    persist(%{state | context: context, task: task, events: []})
  end

  # Every request carries the whole conversation, so only the latest images
  # stay in it. Earlier ones remain as files, at the paths their messages give.
  defp without_images(context) do
    plain = fn
      %{content: parts} = message when is_list(parts) -> %{message | content: Enum.reject(parts, &(&1.type == :image))}
      message -> message
    end

    %{context | messages: Enum.map(context.messages, plain)}
  end

  # Starts a turn with everything that was said during the last one.
  defp continue(%{queue: []} = state), do: state

  defp continue(state) do
    {texts, images} = Enum.unzip(state.queue)
    shown = Enum.map_join(state.queue, "\n\n", fn {text, images} -> shown(text, images) end)
    state |> put_queue([]) |> begin(:user, shown, Enum.join(texts, "\n\n"), List.flatten(images))
  end

  # How a message reads in the conversation, which holds text alone.
  defp shown(text, []), do: text
  defp shown(text, [_]), do: String.trim(text <> "\n[1 image]")
  defp shown(text, images), do: String.trim(text <> "\n[#{length(images)} images]")

  defp put_queue(%{queue: queue} = state, queue), do: state

  defp put_queue(state, queue) do
    broadcast({:queued, queued(queue)})
    %{state | queue: queue}
  end

  defp queued(queue), do: for({text, images} <- queue, do: shown(text, images))

  defp allowance(state), do: state.wake_allowance || Application.get_env(:legion, :wake_allowance, 6)

  # What belongs to the person and so outlasts a reset or a load.
  defp kept(state), do: Map.take(state, [:model_access, :model, :wake_allowance, :wakes, :introduced])

  # Kills the turn and any compile or eval it left running.
  defp halt(state) do
    if state.task, do: Process.demonitor(state.task.ref, [:flush])
    for pid <- Task.Supervisor.children(Legion.Tasks), do: Task.Supervisor.terminate_child(Legion.Tasks, pid)
    %{state | task: nil}
  end

  defp rest(state) do
    broadcast(:idle)
    # Once something has been built here, the person has been shown around.
    introduced = state.introduced or Legion.Library.list() != []
    state = %{state | task: nil, speaking: nil, introduced: introduced}
    Legion.History.record(said_last(state))
    built = Enum.map(state.views, &%{&1 | building: false})
    if built == state.views, do: persist(state), else: put_views(state, built)
  end

  # The history names each change after what was asked for.
  defp said_last(state) do
    case Enum.find(Enum.reverse(state.entries), &(&1.role in [:user, :event])) do
      %{text: text} -> text |> String.split("\n") |> hd() |> String.slice(0, 72)
      nil -> "change"
    end
  end

  # A newer kernel may keep more in the state than the one that built it.
  @impl true
  def code_change(_old, state, _extra) do
    Process.flag(:trap_exit, true)
    Legion.Crashes.attach()
    {:ok, Map.merge(blank(), state)}
  end

  defp blank,
    do: %{
      context: Context.new(),
      entries: [],
      views: [],
      procs: [],
      events: [],
      queue: [],
      introduced: false,
      next_id: 1,
      task: nil,
      speaking: nil,
      model_access: true,
      model: nil,
      wake_allowance: nil,
      wakes: nil,
      wake_timer: nil
    }

  defp snapshot(state),
    do: %{
      entries: state.entries,
      views: state.views,
      procs: state.procs,
      busy: state.task != nil,
      queued: queued(state.queue),
      model_access: state.model_access
    }

  defp add_entry(state, role, text, status \\ nil) do
    entry = %{id: state.next_id, role: role, text: text, status: status}
    broadcast({:entry, entry})
    %{state | entries: state.entries ++ [entry], next_id: state.next_id + 1, speaking: nil}
  end

  defp change_entry(state, id, change) do
    entries =
      Enum.map(state.entries, fn
        %{id: ^id} = entry ->
          entry = change.(entry)
          broadcast({:entry, entry})
          entry

        entry ->
          entry
      end)

    %{state | entries: entries}
  end

  defp put_views(state, views) do
    broadcast({:views, views})
    persist(%{state | views: views})
  end

  defp start_proc(module) do
    case DynamicSupervisor.start_child(Legion.Hive, module) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
      {:error, reason} -> {:error, "#{inspect(module)} did not start: #{inspect(reason)}"}
    end
  rescue
    error -> {:error, "#{inspect(module)} did not start: #{Exception.message(error)}"}
  end

  defp stop_proc(module) do
    for {_, pid, _, [^module]} <- DynamicSupervisor.which_children(Legion.Hive), is_pid(pid) do
      DynamicSupervisor.terminate_child(Legion.Hive, pid)
    end
  end

  defp state_path, do: Path.join(Legion.home(), "state.etf")

  defp persist(state) do
    File.mkdir_p!(Legion.home())

    File.write!(
      state_path() <> ".tmp",
      :erlang.term_to_binary(%{state | task: nil, speaking: nil, wake_timer: nil, queue: []})
    )

    File.rename!(state_path() <> ".tmp", state_path())
    state
  end

  # Anything unreadable means a fresh mind. Fields added since the checkpoint
  # was written take their blank values.
  defp load do
    with {:ok, binary} <- File.read(state_path()),
         {:ok, %{context: %Context{}} = saved} <- decode(binary) do
      saved = Map.merge(blank(), saved)

      settle = fn
        %{status: :running} = entry -> %{entry | status: :error}
        entry -> entry
      end

      views = for view <- saved.views, Code.ensure_loaded?(view.module), do: Map.put(view, :building, false)
      %{saved | entries: Enum.map(saved.entries, settle), views: views}
    else
      _ -> blank()
    end
  end

  defp decode(binary) do
    {:ok, :erlang.binary_to_term(binary)}
  rescue
    ArgumentError -> :error
  end
end
