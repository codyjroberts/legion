defmodule LegionTest do
  use ExUnit.Case

  @page "http://127.0.0.1:4997"
  @compile {:no_warn_undefined,
            [Probe.Safe, Probe.Fragile, Probe.Greeter, Probe.Stable, Probe.A, Probe.Counter, Probe.Adder]}

  alias Legion.{Library, Mind, Tools}

  setup do
    Mind.reset()
    Phoenix.PubSub.subscribe(Legion.PubSub, "legion")
    :ok
  end

  defp say(text) do
    :ok = Mind.say(text)
    assert_receive {:legion, :idle}, 5_000
    Mind.snapshot()
  end

  defp texts(snapshot, role),
    do: for(entry <- snapshot.entries, entry.role == role, do: entry.text)

  describe "library" do
    test "compiles a module into the running VM and remembers it" do
      source = """
      defmodule Probe.Greeter do
        @moduledoc "Greets people by name."
        def hello(name), do: "hello " <> name
      end
      """

      assert {:ok, %{module: Probe.Greeter}} = Library.define(source)
      assert Probe.Greeter.hello("joe") == "hello joe"

      assert [%{module: Probe.Greeter, doc: "Greets people by name.", exports: ["hello/1"]}] =
               Library.list()

      assert {:ok, ^source} = Library.read("Probe.Greeter")
      assert File.read!(Path.join(Legion.home(), "modules/Probe.Greeter.ex")) == source
    end

    test "a failed compile reports why and leaves the running version alone" do
      {:ok, _} = Library.define("defmodule Probe.Stable do\n  def v, do: 1\nend")

      assert {:error, message} =
               Library.define("defmodule Probe.Stable do\n  def v, do: missing_fn()\nend")

      assert message =~ "missing_fn"
      assert Probe.Stable.v() == 1
      assert {:ok, source} = Library.read("Probe.Stable")
      assert source =~ "do: 1"
    end

    test "refuses to replace the kernel, the standard library or a dependency" do
      assert {:error, message} = Library.define("defmodule Enum do\nend")
      assert message =~ "cannot be replaced"
      assert {:error, _} = Library.define("defmodule Legion.Mind do\nend")
      assert {:error, _} = Library.define("defmodule Phoenix.PubSub do\nend")
    end

    test "wants exactly one top-level module" do
      assert {:error, message} = Library.define("1 + 1")
      assert message =~ "one top-level defmodule"
    end

    test "restores from disk in dependency order" do
      # Probe.A needs Probe.B's struct at compile time and sorts before it.
      {:ok, _} = Library.define("defmodule Probe.B do\n  defstruct [:n]\nend")
      {:ok, _} = Library.define("defmodule Probe.A do\n  def new, do: %Probe.B{n: 7}\nend")

      for module <- [Probe.A, Probe.B] do
        :code.purge(module)
        :code.delete(module)
      end

      refute Code.ensure_loaded?(Probe.A)
      Library.restore()
      assert Probe.A.new().n == 7
      assert length(Library.list()) == 2
    end

    test "deletes a module from the VM and from disk" do
      {:ok, _} = Library.define("defmodule Probe.Gone do\n  def x, do: 1\nend")
      assert :ok = Library.delete("Probe.Gone")
      refute Code.ensure_loaded?(Probe.Gone)
      assert Library.list() == []
      refute File.exists?(Path.join(Legion.home(), "modules/Probe.Gone.ex"))
      assert {:error, _} = Library.delete("Probe.Gone")
    end
  end

  describe "tools" do
    test "eval returns the inspected value, or the error" do
      assert {:ok, "3"} = Tools.eval(%{"code" => "1 + 2"})
      assert {:error, message} = Tools.eval(%{"code" => "raise \"boom\""})
      assert message =~ "boom"
    end

    test "show_view exercises a view before it reaches the page" do
      {:ok, _} =
        Library.define("""
        defmodule Probe.BadView do
          use Phoenix.LiveView
          def mount(_params, _session, socket), do: {:ok, socket}
          def render(assigns), do: ~H"<p>{@missing}</p>"
        end
        """)

      assert {:error, message} = Tools.show_view(%{"module" => "Probe.BadView", "title" => "Bad"})
      assert message =~ "missing"
      assert Mind.snapshot().views == []

      {:ok, _} =
        Library.define("""
        defmodule Probe.GoodView do
          use Phoenix.LiveView
          def mount(_params, _session, socket), do: {:ok, assign(socket, n: 1)}
          def render(assigns), do: ~H"<p>count {@n}</p>"
        end
        """)

      assert {:ok, _} = Tools.show_view(%{"module" => "Probe.GoodView", "title" => "Good"})
      assert [%{module: Probe.GoodView, title: "Good"}] = Mind.snapshot().views
      assert {:ok, _} = Tools.hide_view(%{"module" => "Probe.GoodView"})
      assert Mind.snapshot().views == []
    end

    test "supervise starts a process that survives being killed" do
      {:ok, _} =
        Library.define("""
        defmodule Probe.Counter do
          use Agent
          def start_link(_), do: Agent.start_link(fn -> 0 end, name: __MODULE__)
          def bump, do: Agent.get_and_update(__MODULE__, &{&1 + 1, &1 + 1})
        end
        """)

      assert {:ok, _} = Tools.supervise(%{"module" => "Probe.Counter"})
      assert Probe.Counter.bump() == 1
      Process.exit(Process.whereis(Probe.Counter), :kill)
      Process.sleep(50)
      assert Probe.Counter.bump() == 1
    end
  end

  describe "mind" do
    test "builds, checks and reports through the model's tool calls" do
      source = """
      defmodule Probe.Adder do
        @moduledoc "Adds integers."
        def add(a, b), do: a + b
      end
      """

      FakeAnthropic.script([
        [{:text, "Building."}, {:tool, "define_module", %{source: source}}],
        [{:tool, "eval", %{code: "Probe.Adder.add(2, 3)"}}],
        [text: "You can add now."]
      ])

      snapshot = say("make an adder")

      assert Probe.Adder.add(2, 3) == 5
      assert texts(snapshot, :user) == ["make an adder"]
      assert texts(snapshot, :legion) == ["Building.", "You can add now."]
      assert [define, eval] = Enum.filter(snapshot.entries, &(&1.role == :step))
      assert define.text =~ "Probe.Adder" and define.status == :ok
      assert eval.status == :ok
      refute snapshot.busy

      [first, second, third] = FakeAnthropic.requests()

      # The system prompt never varies, so the provider can cache it. What
      # Legion is arrives with the person's message instead.
      assert Jason.encode!(first["system"]) =~ "universal server"
      assert first["system"] == third["system"]
      assert Jason.encode!(first["messages"]) =~ "Nothing has been built yet"

      # Tool results go back to the model within the turn.
      assert Jason.encode!(second["messages"]) =~ "tool_result"
      assert Jason.encode!(second["messages"]) =~ "Compiled Probe.Adder"
      assert Jason.encode!(third["messages"]) =~ ~s("content":"5")

      # On the next message the new module is part of what Legion knows it is.
      FakeAnthropic.script([[text: "Yes."]])
      say("can you add?")
      [fourth] = FakeAnthropic.requests()
      latest = fourth["messages"] |> List.last() |> Jason.encode!()
      assert latest =~ "can you add?"
      assert latest =~ "Probe.Adder: Adds integers."
      assert latest =~ "add/2"
    end

    test "a view shown during a turn is marked as being built until the turn ends" do
      source = "defmodule Probe.Early do\n  use Phoenix.LiveView\n  def render(assigns), do: ~H\"<p>rough</p>\"\nend"

      FakeAnthropic.script([
        [{:tool, "define_module", %{source: source}}],
        [{:tool, "show_view", %{module: "Probe.Early", title: "Early"}}],
        [{:tool, "define_module", %{source: String.replace(source, "rough", "better")}}],
        [text: "Done."]
      ])

      :ok = Mind.say("build it where I can watch")
      assert_receive {:legion, {:views, [%{module: Probe.Early, building: true, rev: 0}]}}, 5_000
      assert_receive {:legion, {:views, [%{building: true, rev: 1}]}}, 5_000
      assert_receive {:legion, :idle}, 5_000
      assert [%{building: false, rev: 1}] = Mind.snapshot().views
      body = Req.get!(@page <> "/").body
      assert body =~ ~s(id="view-Probe-Early")
      refute body =~ "is-building"

      # Changing it in a later turn refreshes it without calling it unfinished.
      FakeAnthropic.script([
        [{:tool, "define_module", %{source: String.replace(source, "rough", "best")}}],
        [{:tool, "show_view", %{module: "Probe.Early", title: "Early"}}],
        [text: "Changed."]
      ])

      :ok = Mind.say("tweak it")
      assert_receive {:legion, {:views, [%{building: false, rev: 2}]}}, 5_000
      assert_receive {:legion, {:views, [%{building: false, rev: 3}]}}, 5_000
      assert_receive {:legion, :idle}, 5_000
      refute_received {:legion, {:views, [%{building: true}]}}
    end

    test "with model access off nothing reaches the model, and the setting outlives a reset" do
      on_exit(fn -> Mind.set_model_access(true) end)
      assert Mind.model_access?()

      :ok = Mind.set_model_access(false)
      assert_receive {:legion, {:model_access, false}}
      refute Mind.model_access?()
      assert Mind.say("are you there?") == {:error, :off}
      assert Mind.snapshot().entries == []

      :ok = Mind.reset()
      assert_receive {:legion, :idle}
      refute Mind.model_access?()

      :ok = Mind.set_model_access(true)
      FakeAnthropic.script([[text: "Here."]])
      :ok = Mind.say("are you there?")
      assert_receive {:legion, :idle}, 5_000
      assert texts(Mind.snapshot(), :legion) == ["Here."]
    end

    test "turning model access off stops a turn in progress" do
      on_exit(fn -> Mind.set_model_access(true) end)
      FakeAnthropic.script([[{:tool, "eval", %{code: "Process.sleep(5_000)"}}], [text: "never said"]])

      :ok = Mind.say("take your time")
      assert_receive {:legion, {:entry, %{role: :step}}}, 5_000
      :ok = Mind.set_model_access(false)
      assert_receive {:legion, :idle}, 1_000
      snapshot = Mind.snapshot()
      refute snapshot.busy
      assert "Stopped: model access was turned off." in texts(snapshot, :error)
      refute "never said" in texts(snapshot, :legion)
    end

    test "an upgrade keeps the conversation and fills in state a newer kernel expects" do
      FakeAnthropic.script([[text: "Noted."]])
      :ok = Mind.say("remember this")
      assert_receive {:legion, :idle}, 5_000

      # Stand in for a Mind started by an older kernel, which kept less.
      :sys.replace_state(Mind, &Map.delete(&1, :model_access))

      assert {:ok, modules} = Legion.Upgrade.run()
      assert is_list(modules)
      assert Mind.model_access?()
      assert texts(Mind.snapshot(), :legion) == ["Noted."]
    end

    test "an upgrade brings in a newer version by fast-forward only, and never touches local work" do
      root = Path.join(System.tmp_dir!(), "legion-upgrade-#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(root) end)
      [origin, clone, plain] = for name <- ~w(origin clone plain), do: Path.join(root, name)
      File.mkdir_p!(plain)

      git = fn dir, args ->
        identity = ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "init.defaultBranch=main"]
        {_out, 0} = System.cmd("git", identity ++ args, cd: dir, stderr_to_stdout: true)
      end

      commit = fn dir, file ->
        File.write!(Path.join(dir, file), file)
        git.(dir, ["add", "."])
        git.(dir, ["commit", "-q", "-m", "Add #{file}"])
      end

      File.mkdir_p!(origin)
      git.(origin, ["init", "-q"])
      commit.(origin, "one")
      git.(root, ["clone", "-q", origin, clone])

      # Already the latest, or nowhere to get a newer one from.
      assert Legion.Upgrade.fetch(clone) == {:ok, nil}
      assert Legion.Upgrade.fetch(plain) == {:ok, nil}
      assert Legion.Upgrade.fetch(origin) == {:ok, nil}

      # A newer version comes in, beside local edits that are not in its way,
      # with what changed for the model to put into words.
      commit.(origin, "two")
      commit.(origin, "three")
      File.write!(Path.join(clone, "scratch"), "mine")
      assert {:ok, %{from: from, to: to, news: news}} = Legion.Upgrade.fetch(clone)
      assert from != to
      assert news =~ "Add two"
      assert news =~ "Add three"
      assert news =~ "2 files changed"
      assert File.exists?(Path.join(clone, "three"))
      assert File.read!(Path.join(clone, "scratch")) == "mine"

      # Source that has gone its own way is left exactly as it is.
      commit.(clone, "local")
      commit.(origin, "four")
      assert {:error, why} = Legion.Upgrade.fetch(clone)
      assert why =~ "changes of its own"
      refute File.exists?(Path.join(clone, "four"))
      assert File.exists?(Path.join(clone, "local"))

      # A remote that cannot be reached is said, not guessed at.
      File.rm_rf!(origin)
      assert {:error, "the remote could not be reached" <> _} = Legion.Upgrade.fetch(clone)
    end

    test "the kernel can start a turn to tell the person something they asked for, unless busy or switched off" do
      FakeAnthropic.script([[text: "You can now ask which models you have."]])
      :ok = Mind.brief("Upgraded.", "From the kernel: Add Legion.Model.available")
      assert_receive {:legion, :idle}, 5_000

      [request] = FakeAnthropic.requests()
      assert Jason.encode!(request["messages"]) =~ "Add Legion.Model.available"
      assert [%{role: :event, text: "Upgraded."}, %{role: :legion, text: "You can now" <> _}] = Mind.snapshot().entries

      :ok = Mind.set_model_access(false)
      assert Mind.brief("Upgraded.", "news") == {:error, :off}
      :ok = Mind.set_model_access(true)
    end

    test "Legion rebuilds and loads its own kernel, and says so in the conversation" do
      :ok = Legion.Upgrade.start()
      assert_receive {:legion, {:entry, %{role: :step, text: "upgrade kernel", status: :running}}}, 5_000
      assert_receive {:legion, {:entry, %{role: :step, text: "upgrade kernel: " <> _, status: :ok}}}, 60_000
    end

    test "an orderly shutdown keeps what was said just before it" do
      Mind.entry(:step, "upgrade kernel: restarting on the new build", :ok)
      :ok = Supervisor.terminate_child(Legion.Supervisor, Mind)
      {:ok, _pid} = Supervisor.restart_child(Legion.Supervisor, Mind)
      assert "upgrade kernel: restarting on the new build" in texts(Mind.snapshot(), :step)
    end

    test "with no model named, Legion chooses one from what it can reach" do
      alias Legion.Model

      # Anthropic if it can be reached, and also when nothing can, so that the
      # failure names a key to set.
      assert Model.choose(%{"anthropic" => [], "openai" => []}) == "anthropic:claude-opus-5-5"
      assert Model.choose(%{}) == "anthropic:claude-opus-5-5"

      # OpenAI itself is not asked what it has. A gateway is, and one that
      # does not answer still leaves Legion with a model to try.
      assert Model.choose(%{"openai" => []}) == "openai:gpt-6.2-sol"
      assert Model.choose(%{"openai" => [base_url: "http://127.0.0.1:1"]}) == "openai:gpt-6.2-sol"

      # What can be switched to is whatever the gateway lists, as specs.
      providers = Application.get_env(:legion, :providers)
      on_exit(fn -> Application.put_env(:legion, :providers, providers) end)

      {:ok, gateway} = Bandit.start_link(plug: FakeGateway, port: 0, ip: {127, 0, 0, 1})
      {:ok, {_ip, port}} = ThousandIsland.listener_info(gateway)
      Application.put_env(:legion, :providers, %{"openai" => [base_url: "http://127.0.0.1:#{port}/v1"]})
      # Each once, with who the gateway says serves it.
      # Only those that can hold a conversation are offered.
      assert Model.available() == [
               %{spec: "openai:gpt-6.2-sol", from: "chatgpt"},
               %{spec: "openai:fireworks/kimi", from: "fireworks"},
               %{spec: "openai:gpt-9-new", from: "chatgpt"}
             ]

      # A model newer than the library's catalog is spoken to the way the
      # gateway says it must be, and not by a guess from its name.
      surface = fn spec ->
        :ok = Model.set(spec)
        {model, _options} = Model.request()
        model = if is_binary(model), do: elem(ReqLLM.model(model), 1), else: model
        {:ok, surface, _module, _warnings} = ReqLLM.RequestPlan.openai_surface(model)
        surface
      end

      assert surface.("openai:gpt-9-new") == :openai_responses
      assert surface.("openai:fireworks/kimi") == :openai_chat_completions
      Application.put_env(:legion, :providers, %{"openai" => [base_url: "http://127.0.0.1:1"]})
      assert surface.("openai:gpt-9-new") == :openai_chat_completions
      :ok = Model.reset()

      Application.put_env(:legion, :providers, %{"openai" => [base_url: "http://127.0.0.1:1"]})
      assert Model.available() == []
      Application.put_env(:legion, :providers, %{"anthropic" => []})
      assert Model.available() == []

      # From what a gateway serves: the usual model, or else its first.
      assert Model.pick(["fireworks/kimi", "gpt-6.2-sol"]) == "gpt-6.2-sol"
      assert Model.pick(["fireworks/kimi", "fireworks/glm"]) == "fireworks/kimi"
    end

    test "the model can be changed while running and the choice outlives a reset" do
      on_exit(fn -> Legion.Model.reset() end)
      default = Legion.Model.get()
      assert {default.spec, default.options} == {"anthropic:claude-opus-5-5", []}

      # Each provider gets what it needs, with the person's options on top.
      {_spec, reach} = Legion.Model.request()
      assert reach[:base_url] == "http://127.0.0.1:4996"
      assert reach[:provider_options][:anthropic_prompt_cache]

      assert {:error, _why} = Legion.Model.set("nobody:no-such-model")
      assert Legion.Model.get() == default

      :ok =
        Legion.Model.set("openai:gpt-6.2-sol",
          base_url: "http://127.0.0.1:1/v1",
          provider_options: [reasoning_effort: :low]
        )

      {spec, reach} = Legion.Model.request()
      assert spec == "openai:gpt-6.2-sol"
      assert reach[:base_url] == "http://127.0.0.1:1/v1"
      assert reach[:provider_options] == [store: false, reasoning_effort: :low]

      :ok = Mind.reset()
      assert Legion.Model.get().spec == "openai:gpt-6.2-sol"

      :ok = Legion.Model.reset()
      assert Legion.Model.get() == default
    end

    test "a tool failure is fed back so the model can fix it" do
      FakeAnthropic.script([
        [{:tool, "define_module", %{source: "defmodule Probe.Oops do\n  def x, do: nope()\nend"}}],
        [text: "That failed."]
      ])

      snapshot = say("break something")
      assert [%{status: :error}] = Enum.filter(snapshot.entries, &(&1.role == :step))
      [_, second] = FakeAnthropic.requests()
      assert Jason.encode!(second["messages"]) =~ "nope"
    end

    test "an API failure surfaces as an error and leaves Legion ready" do
      FakeAnthropic.script([{:status, 401}])
      {snapshot, _log} = ExUnit.CaptureLog.with_log(fn -> say("hello") end)
      assert [_error] = texts(snapshot, :error)
      refute snapshot.busy

      FakeAnthropic.script([[text: "Back."]])
      assert "Back." in texts(say("again"), :legion)
    end

    test "the first thing ever built here is marked for the model, once, and a reset does not bring it back" do
      :sys.replace_state(Mind, &%{&1 | introduced: false})
      source = "defmodule Probe.First do\n  def one, do: 1\nend"

      # The message that carried these words, as the model was last sent it.
      sent = fn words ->
        messages = FakeAnthropic.requests() |> List.last() |> Map.fetch!("messages")
        messages |> Enum.map(&Jason.encode!/1) |> Enum.find(&(&1 =~ words))
      end

      FakeAnthropic.script([[text: "Hello."]])
      say("hello")
      assert sent.("hello") =~ "First build: yes"

      FakeAnthropic.script([[{:tool, "define_module", %{source: source}}], [text: "Built."]])
      say("build something")
      assert sent.("build something") =~ "First build: yes"

      FakeAnthropic.script([[text: "More."]])
      say("and more")
      refute sent.("and more") =~ "First build"

      Mind.reset()
      assert_receive {:legion, :idle}
      FakeAnthropic.script([[text: "Blank again."]])
      say("hello again")
      refute sent.("hello again") =~ "First build"
    end

    test "what is said while working waits, and is sent together when the turn ends" do
      FakeAnthropic.script([[text: "Done."], [text: "Both done."]])
      :ok = Mind.say("one")
      :ok = Mind.say("two")
      :ok = Mind.say("three")
      assert Mind.snapshot().queued == ["two", "three"]
      assert texts(Mind.snapshot(), :user) == ["one"]

      assert_receive {:legion, :idle}, 5_000
      assert_receive {:legion, {:queued, []}}, 5_000
      assert_receive {:legion, :idle}, 5_000

      snapshot = Mind.snapshot()
      assert snapshot.queued == []
      assert texts(snapshot, :user) == ["one", "two\n\nthree"]
      assert "Both done." in texts(snapshot, :legion)
      [_, second] = FakeAnthropic.requests()
      assert Jason.encode!(second["messages"]) =~ "three"
    end

    test "an image goes to the model with the message, and the model is told where it is kept" do
      path = Path.join(Legion.data_dir(), "probe.png")
      File.write!(path, "not really a png")

      FakeAnthropic.script([[text: "A fine picture."]])
      :ok = Mind.say("what is this?", [%{path: path, type: "image/png"}])
      assert_receive {:legion, :idle}, 5_000

      assert texts(Mind.snapshot(), :user) == ["what is this?\n[1 image]"]
      [request] = FakeAnthropic.requests()
      [text, image] = List.last(request["messages"])["content"]
      assert text["text"] =~ "what is this?"
      assert text["text"] =~ path
      assert %{"type" => "base64", "media_type" => "image/png", "data" => data} = image["source"]
      assert Base.decode64!(data) == "not really a png"

      # The image stays in view for what is said next, until another replaces it.
      FakeAnthropic.script([[text: "Still a fine picture."], [text: "A second picture."]])
      say("and its colours?")
      other = Path.join(Legion.data_dir(), "other.png")
      File.write!(other, "another")
      :ok = Mind.say("and this one?", [%{path: other, type: "image/png"}])
      assert_receive {:legion, :idle}, 5_000

      images = fn request ->
        for %{"content" => parts} <- request["messages"], is_list(parts), %{"type" => "image"} = part <- parts do
          Base.decode64!(part["source"]["data"])
        end
      end

      [second, third] = FakeAnthropic.requests()
      assert images.(second) == ["not really a png"]
      assert images.(third) == ["another"]
    end

    test "stopping a turn sends what was waiting, and /clear drops it" do
      FakeAnthropic.script([[text: "Never mind."], [text: "Corrected."]])
      :ok = Mind.say("go left")
      :ok = Mind.say("no, go right")
      :ok = Mind.stop()
      assert_receive {:legion, :idle}, 5_000
      assert_receive {:legion, :idle}, 5_000
      assert texts(Mind.snapshot(), :user) == ["go left", "no, go right"]

      FakeAnthropic.script([[text: "Unheard."]])
      :ok = Mind.say("one")
      :ok = Mind.say("two")
      :ok = Mind.clear()
      assert %{queued: [], busy: false, entries: []} = Mind.snapshot()
    end

    test "conversation, views and processes survive a kernel restart" do
      {:ok, _} =
        Library.define("""
        defmodule Probe.Kept do
          use Phoenix.LiveView
          def render(assigns), do: ~H"<p>kept</p>"
        end
        """)

      {:ok, _} = Tools.show_view(%{"module" => "Probe.Kept", "title" => "Kept"})
      FakeAnthropic.script([[text: "Remembered."]])
      say("remember me")

      Process.exit(Process.whereis(Mind), :kill)
      Process.sleep(100)

      snapshot = Mind.snapshot()
      assert "Remembered." in texts(snapshot, :legion)
      assert [%{module: Probe.Kept}] = snapshot.views
    end

    test "clear forgets the conversation but keeps what was built" do
      {:ok, _} = Library.define("defmodule Probe.Stays do\n  def x, do: 1\nend")
      FakeAnthropic.script([[text: "Hi."]])
      say("hi")
      Mind.clear()
      assert Mind.snapshot().entries == []
      assert [%{module: Probe.Stays}] = Library.list()
    end
  end

  describe "web" do
    test "serves the blank canvas: one input, nothing else" do
      response = Req.get!("#{@page}/")
      assert response.status == 200
      assert response.body =~ ~s(id="composer")
      assert response.body =~ "is-blank"
      refute response.body =~ ~s(class="view")
    end

    test "the composer lists every command, so that typing / can offer them" do
      body = Req.get!("#{@page}/").body
      assert body =~ ~s(role="combobox")
      assert body =~ ~s(id="commands")

      for command <- ~w(model upgrade save load saves clear reset) do
        assert body =~ ~s(id="command-#{command}")
      end

      assert Req.get!("#{@page}/assets/app.js").body =~ "aria-activedescendant"
    end

    test "a built view is on the page, and a broken one cannot take the page down" do
      {:ok, _} =
        Library.define("""
        defmodule Probe.Fragile do
          use Phoenix.LiveView
          def mount(_params, _session, socket), do: {:ok, assign(socket, n: Probe.Missing.count())}
          def render(assigns), do: ~H"<p>{@n}</p>"
        end
        """)

      # Past the exercise, as a view whose process died after it was shown.
      Mind.show(Probe.Fragile, "Fragile")
      response = Req.get!("#{@page}/")
      assert response.status == 200
      assert response.body =~ "has-views"
      assert response.body =~ "Fragile"
    end
  end

  describe "hardening" do
    test "the exercise accepts streams and the socket assign" do
      {:ok, _} =
        Library.define("""
        defmodule Probe.Streamed do
          use Phoenix.LiveView
          def mount(_params, _session, socket), do: {:ok, stream(socket, :rows, [%{id: 1, name: "a"}])}

          def render(assigns) do
            ~H\"\"\"
            <ul id="rows" phx-update="stream" data-live={connected?(@socket)}>
              <li :for={{id, row} <- @streams.rows} id={id}>{row.name}</li>
            </ul>
            \"\"\"
          end
        end
        """)

      assert {:ok, _} = Tools.show_view(%{"module" => "Probe.Streamed", "title" => "Rows"})
    end

    test "clear during a turn stops it, and its late commit cannot bring the conversation back" do
      FakeAnthropic.script([[{:tool, "eval", %{code: "Process.sleep(2_000)"}}], [text: "Late."]])
      :ok = Mind.say("slow one")
      Process.sleep(300)
      Mind.clear()
      assert_receive {:legion, :idle}, 1_000
      Process.sleep(200)
      assert Mind.snapshot().entries == []

      FakeAnthropic.script([[text: "Fresh."]])
      say("new start")
      [request] = FakeAnthropic.requests()
      refute Jason.encode!(request["messages"]) =~ "slow one"
    end

    test "a view whose module did not come back is dropped on restart" do
      {:ok, _} =
        Library.define(
          "defmodule Probe.Lost do\n  use Phoenix.LiveView\n  def render(assigns), do: ~H\"<p>x</p>\"\nend"
        )

      {:ok, _} = Tools.show_view(%{"module" => "Probe.Lost", "title" => "Lost"})
      :code.purge(Probe.Lost)
      :code.delete(Probe.Lost)
      Process.exit(Process.whereis(Mind), :kill)
      Process.sleep(100)
      assert Mind.snapshot().views == []
    end
  end

  describe "client" do
    test "a hook is saved, served with the page and listed in what Legion knows" do
      source = "{ mounted() { this.el.textContent = 'hi'; } }"
      assert {:ok, _} = Tools.define_hook(%{"name" => "Hello", "source" => source})
      assert {:ok, ^source} = Tools.read_client(%{"name" => "Hello"})

      script = Req.get!("#{@page}/assets/hooks.js").body
      assert script =~ "window.LegionHookSources"
      assert script =~ "this.el.textContent"

      FakeAnthropic.script([[text: "Ok."]])
      say("what hooks do you have?")
      [request] = FakeAnthropic.requests()
      assert Jason.encode!(request["messages"]) =~ "Client hooks: Hello."
    end

    test "a hook cannot take a shell hook's name or an odd one" do
      assert {:error, _} = Tools.define_hook(%{"name" => "Composer", "source" => "{}"})
      assert {:error, _} = Tools.define_hook(%{"name" => "../x", "source" => "{}"})
    end

    test "the shell stylesheet is laid over the page, and ?plain leaves it and the hooks out" do
      assert {:ok, _} = Tools.style_shell(%{"css" => ":root { --accent: hotpink; }"})
      assert {:ok, _} = Tools.define_hook(%{"name" => "Hello", "source" => "{}"})

      page = Req.get!("#{@page}/").body
      assert page =~ "--accent: hotpink"
      assert page =~ "/assets/hooks.js"

      plain = Req.get!("#{@page}/?plain").body
      assert plain =~ ~s(id="composer")
      refute plain =~ "hotpink"
      refute plain =~ "/assets/hooks.js"

      assert {:error, _} = Tools.style_shell(%{"css" => "</style><script>"})
    end

    test "browser errors reach the model once" do
      Mind.browser_error("TypeError: chart is not a function")
      FakeAnthropic.script([[text: "Fixed."], [text: "Fine."]])
      say("the chart is blank")
      say("thanks")
      [first, second] = FakeAnthropic.requests() |> Enum.map(&(&1["messages"] |> List.last() |> Jason.encode!()))
      assert first =~ "chart is not a function"
      refute second =~ "chart is not a function"
    end

    test "a library is fetched once and then served from Legion's own home" do
      assert {:ok, "/vendor/lib.js"} = Legion.Client.vendor("lib.js", "#{@page}/assets/app.js")
      response = Req.get!("#{@page}/vendor/lib.js", decode_body: false)
      assert response.body == Req.get!("#{@page}/assets/app.js", decode_body: false).body
      assert hd(response.headers["content-type"]) =~ "javascript"

      assert {:error, _} = Legion.Client.vendor("../x.js", "#{@page}/assets/app.js")
      assert {:error, _} = Legion.Client.vendor("gone.js", "#{@page}/assets/nothing.js")
      assert Req.get!("#{@page}/vendor/gone.js").status == 404
      assert Req.get!("#{@page}/vendor/..%2Fsecret").status == 404

      Mind.reset()
      assert Req.get!("#{@page}/vendor/lib.js").status == 404
    end

    test "reset wipes what Legion wrote for the browser" do
      {:ok, _} = Tools.define_hook(%{"name" => "Hello", "source" => "{}"})
      {:ok, _} = Tools.style_shell(%{"css" => "body { color: red; }"})
      Mind.reset()
      assert Legion.Client.hooks() == %{}
      assert Legion.Client.style() == ""
    end
  end

  describe "notes" do
    test "what Legion remembers reaches the model with every message, and outlasts /clear" do
      FakeAnthropic.script([[text: "Ok."]])
      say("hello")
      [request] = FakeAnthropic.requests()
      assert Jason.encode!(request["messages"]) =~ "Notes: none"

      assert {:ok, _} = Tools.remember(%{"notes" => "The person wants dates as 6 December."})
      Mind.clear()
      assert_receive {:legion, :idle}

      FakeAnthropic.script([[text: "Ok."]])
      say("what is the date?")
      [request] = FakeAnthropic.requests()
      assert Jason.encode!(request["messages"]) =~ "The person wants dates as 6 December."
    end

    test "remembering replaces the notes whole, and refuses more than fits" do
      {:ok, _} = Tools.remember(%{"notes" => "first"})
      {:ok, _} = Tools.remember(%{"notes" => "second"})
      assert Legion.Notes.read() == "second"

      assert {:error, message} = Tools.remember(%{"notes" => String.duplicate("x", 5_000)})
      assert message =~ "4000"
      assert Legion.Notes.read() == "second"
    end

    test "reset forgets the notes" do
      {:ok, _} = Tools.remember(%{"notes" => "something"})
      Mind.reset()
      assert Legion.Notes.read() == ""
    end
  end

  describe "saves" do
    test "a saved Legion comes back whole after a reset, and the one it replaced is kept" do
      {:ok, _} =
        Tools.define_module(%{
          "source" => """
          defmodule Probe.Kept do
            use Phoenix.LiveView
            def mount(_params, _session, socket), do: {:ok, socket}
            def render(assigns), do: ~H"<p>kept</p>"
          end
          """
        })

      {:ok, _} = Tools.show_view(%{"module" => "Probe.Kept", "title" => "Kept"})
      {:ok, _} = Tools.remember(%{"notes" => "a lesson"})
      File.write!(Path.join(Legion.data_dir(), "facts.txt"), "one")
      FakeAnthropic.script([[text: "Hello there."]])
      say("hello")

      assert :ok = Legion.Saves.save("first")
      assert "first" in Legion.Saves.list()

      Mind.reset()
      File.rm_rf!(Legion.data_dir())
      refute Code.ensure_loaded?(Probe.Kept)
      {:ok, _} = Tools.remember(%{"notes" => "the fresh one"})

      {:ok, _} =
        Tools.define_module(%{"source" => "defmodule Probe.Fresh do\n  @moduledoc \"Fresh.\"\n  def x, do: 1\nend\n"})

      assert :ok = Legion.Saves.load("first")
      assert_receive {:legion, :reload}
      assert [%{module: Probe.Kept}] = Library.list()
      assert Code.ensure_loaded?(Probe.Kept)
      snapshot = Mind.snapshot()
      assert [%{module: Probe.Kept, title: "Kept"}] = snapshot.views
      assert "Hello there." in texts(snapshot, :legion)
      assert Legion.Notes.read() == "a lesson"
      assert File.read!(Path.join(Legion.data_dir(), "facts.txt")) == "one"

      assert "previous" in Legion.Saves.list()
      assert :ok = Legion.Saves.load("previous")
      assert Legion.Notes.read() == "the fresh one"
      assert [%{module: Probe.Fresh}] = Library.list()
    end

    test "a save that cannot be loaded changes nothing" do
      {:ok, _} =
        Tools.define_module(%{"source" => "defmodule Probe.Safe do\n  @moduledoc \"Safe.\"\n  def x, do: 1\nend\n"})

      :ok = Legion.Saves.save("broken")
      broken = Path.join([Legion.home(), "saves", "broken", "modules"])
      File.chmod!(broken, 0o000)
      on_exit(fn -> File.chmod(broken, 0o755) end)

      assert {:error, message} = Legion.Saves.load("broken")
      assert message =~ "nothing was changed"
      assert [%{module: Probe.Safe}] = Library.list()
      assert Probe.Safe.x() == 1
    end

    test "a save needs a plain name, and a load needs a save" do
      assert {:error, _} = Legion.Saves.save("../escape")
      assert {:error, _} = Legion.Saves.save("")
      assert {:error, _} = Legion.Saves.save("previous")
      assert {:error, message} = Legion.Saves.load("missing")
      assert message =~ "missing"
    end
  end

  describe "history" do
    test "each turn that changes Legion is committed, and old versions can be read back" do
      v1 = "defmodule Probe.Hist do\n  @moduledoc \"One.\"\n  def v, do: 1\nend\n"
      v2 = "defmodule Probe.Hist do\n  @moduledoc \"Two.\"\n  def v, do: 2\nend\n"

      FakeAnthropic.script([[{:tool, "define_module", %{"source" => v1}}], [text: "Done."]])
      say("make the first version")
      FakeAnthropic.script([[{:tool, "define_module", %{"source" => v2}}], [text: "Done."]])
      say("make the second version")

      assert {:ok, log} = Legion.History.git(~w(log --format=%s))
      assert ["make the second version", "make the first version" | _] = String.split(log, "\n", trim: true)
      assert {:ok, ^v1} = Legion.History.git(["show", "HEAD~1:modules/Probe.Hist.ex"])
      assert {:ok, ""} = Legion.History.git(~w(status --porcelain))
    end

    test "the history leaves out the person's data and the secret" do
      File.write!(Path.join(Legion.data_dir(), "private.txt"), "mine")
      {:ok, _} = Tools.remember(%{"notes" => "tracked"})
      Legion.History.record("notes")
      assert {:ok, files} = Legion.History.git(~w(ls-files))
      assert files =~ "notes.md"
      refute files =~ "private.txt"
      refute files =~ "secret"
      refute files =~ "state.etf"
    end
  end

  describe "checks" do
    test "a module's check/0 runs after every definition, and a failure is reported" do
      good =
        "defmodule Probe.Sums do\n  @moduledoc \"Adds.\"\n  def add(a, b), do: a + b\n  def check, do: (3 = add(1, 2); :ok)\nend\n"

      assert {:ok, result} = Tools.define_module(%{"source" => good})
      refute result =~ "failing"
      assert Legion.Checks.run() == []

      bad = String.replace(good, "a + b", "a - b")
      assert {:ok, result} = Tools.define_module(%{"source" => bad})
      assert result =~ "Probe.Sums.check/0"

      other = "defmodule Probe.Other do\n  @moduledoc \"Other.\"\n  def x, do: 1\nend\n"
      assert {:ok, result} = Tools.define_module(%{"source" => other})
      assert result =~ "Probe.Sums.check/0"
    end
  end

  describe "waking" do
    setup do
      on_exit(fn -> Mind.set_wake_allowance(nil) end)
    end

    test "with no allowance an event waits for the person's next message" do
      Mind.wake("backup", "the nightly backup failed")
      Process.sleep(100)
      refute Mind.snapshot().busy

      FakeAnthropic.script([[text: "I see."], [text: "Yes."]])
      say("anything new?")
      say("sure?")
      [first, second] = FakeAnthropic.requests() |> Enum.map(&(&1["messages"] |> List.last() |> Jason.encode!()))
      assert first =~ "[backup] the nightly backup failed"
      refute second =~ "nightly backup"
    end

    test "with an allowance an event starts a turn that is marked as not the person's" do
      Mind.set_wake_allowance(1)
      FakeAnthropic.script([[text: "Fixed the backup."]])
      Mind.wake("backup", "the nightly backup failed")
      Mind.wake("backup", "the nightly backup failed")
      Mind.wake("mail", "a message arrived")
      assert_receive {:legion, :busy}, 1_000
      assert_receive {:legion, :idle}, 5_000

      [request] = FakeAnthropic.requests()
      message = request["messages"] |> List.last() |> Jason.encode!()
      assert message =~ "not from the person"
      assert message =~ "[backup] the nightly backup failed"
      assert message =~ "[mail] a message arrived"
      assert length(String.split(message, "nightly backup")) == 2

      snapshot = Mind.snapshot()
      assert [event] = texts(snapshot, :event)
      assert event =~ "backup"
      assert texts(snapshot, :user) == []
      assert "Fixed the backup." in texts(snapshot, :legion)

      # The day's allowance is spent, so the next event waits.
      Mind.wake("backup", "it failed again")
      Process.sleep(100)
      refute Mind.snapshot().busy
    end

    test "a generated process that crashes is an event" do
      {:ok, _} =
        Library.define("""
        defmodule Probe.Fragile do
          use GenServer
          def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
          def init(nil), do: {:ok, nil}
          def handle_cast(:break, _state), do: raise("the fragile thing broke")
        end
        """)

      {:ok, _} = Tools.supervise(%{"module" => "Probe.Fragile"})

      ExUnit.CaptureLog.capture_log(fn ->
        GenServer.cast(Probe.Fragile, :break)
        Process.sleep(200)
      end)

      FakeAnthropic.script([[text: "I see."]])
      say("anything new?")
      [request] = FakeAnthropic.requests()
      assert Jason.encode!(request["messages"]) =~ "the fragile thing broke"
    end

    test "nothing wakes Legion while the model is switched off" do
      Mind.set_wake_allowance(5)
      Mind.set_model_access(false)
      Mind.wake("backup", "failed")
      Process.sleep(100)
      refute Mind.snapshot().busy
      Mind.set_model_access(true)
    end
  end

  describe "other Legions" do
    test "one bus stays inside this Legion and one reaches the Legions joined to it" do
      assert {:ok, {Legion.PubSub.Local, _, _}} = Registry.meta(Legion.PubSub, :pubsub)
      assert {:ok, {Phoenix.PubSub.PG2, _, _}} = Registry.meta(Legion.Shared, :pubsub)

      # The private bus still delivers here, by every route.
      Phoenix.PubSub.subscribe(Legion.PubSub, "probe")
      Phoenix.PubSub.broadcast(Legion.PubSub, "probe", :all)
      Phoenix.PubSub.direct_broadcast(node(), Legion.PubSub, "probe", :direct)
      assert_receive :all
      assert_receive :direct
      assert {:error, :local_only} = Phoenix.PubSub.direct_broadcast(:legion@elsewhere, Legion.PubSub, "probe", :no)
    end

    test "a Legion is looked for on every machine online in the tailnet, and the model is told who has joined" do
      status = %{
        "Self" => %{"DNSName" => "here.tail.ts.net.", "Online" => true},
        "Peer" => %{
          "a" => %{"DNSName" => "other.tail.ts.net.", "Online" => true},
          "b" => %{"DNSName" => "asleep.tail.ts.net.", "Online" => false},
          "c" => %{"DNSName" => "", "Online" => true}
        }
      }

      [name, _host] = node() |> Atom.to_string() |> String.split("@")
      assert Legion.Peers.on_tailnet(status) == [:"#{name}@other.tail.ts.net"]
      assert Legion.Peers.on_tailnet(%{}) == []

      # Nothing is tried from the test suite, which is not a distributed node.
      assert Legion.Peers.candidates() == []
      assert Legion.Peers.list() == []

      FakeAnthropic.script([[text: "Alone."]])
      say("who else is there?")
      [request] = FakeAnthropic.requests()
      assert Jason.encode!(request["messages"]) =~ "Other Legions joined: none."
    end
  end

  describe "where Legion runs" do
    test "a note about the host, when the installer left one, is part of the fixed prompt" do
      plain = Legion.Prompt.identity()
      refute plain =~ "WHERE LEGION IS RUNNING"

      path = Path.join(Legion.home(), "host.md")
      File.write!(path, "This Legion runs on a test bench.\n")
      Application.put_env(:legion, :about, path)
      on_exit(fn -> Application.delete_env(:legion, :about) end)

      assert Legion.Prompt.identity() == plain <> "\nWHERE LEGION IS RUNNING\nThis Legion runs on a test bench.\n"

      FakeAnthropic.script([[text: "On a bench."]])
      say("where are you?")
      [request] = FakeAnthropic.requests()
      assert Jason.encode!(request["system"]) =~ "runs on a test bench"

      # A note that has gone missing changes nothing.
      File.rm!(path)
      assert Legion.Prompt.identity() == plain
    end

    test "the note shipped for exe.dev is short enough to send every time" do
      assert byte_size(File.read!("deploy/exe.md")) < 3_000
    end
  end

  describe "the relay for a boxed-in Legion" do
    test "passes a model request to the gateway and streams the answer back" do
      FakeAnthropic.script([[text: "Through the relay."]])

      conn =
        Plug.Test.conn(:post, "/v1/messages", ~s({"model":"m","stream":true,"messages":[]}))
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> Plug.Conn.put_req_header("anthropic-version", "2023-06-01")
        |> Legion.Relay.call("http://127.0.0.1:4996")

      assert conn.status == 200
      assert conn.state == :chunked
      assert conn.resp_body =~ "message_start"
      assert conn.resp_body =~ "message_stop"
      assert [%{"model" => "m"}] = FakeAnthropic.requests()
    end

    test "refuses everything that is not a model request" do
      FakeAnthropic.script([])

      for {method, path} <- [{:get, "/"}, {:post, "/v1/files"}, {:get, "/v1/messages"}, {:delete, "/v1/models"}] do
        conn = Plug.Test.conn(method, path) |> Legion.Relay.call("http://127.0.0.1:4996")
        assert conn.status == 404
      end

      assert FakeAnthropic.requests() == []
    end

    test "says so when the gateway cannot be reached" do
      conn = Plug.Test.conn(:get, "/v1/models") |> Legion.Relay.call("http://127.0.0.1:1")
      assert conn.status == 502
    end
  end

  describe "operators and visitors" do
    setup do
      Application.put_env(:legion, :owners, ["owner@example.com"])
      on_exit(fn -> Application.put_env(:legion, :owners, []) end)
    end

    defp page(headers), do: Req.get!(@page <> "/", headers: headers).body

    test "the owner, as the proxy names them, gets the composer and the conversation" do
      Mind.entry(:legion, "a private remark")
      body = page([{"x-exedev-email", "owner@example.com"}])
      assert body =~ ~s(id="composer")
      assert body =~ "a private remark"
      refute body =~ "is-visitor"
    end

    test "anyone else sees what Legion built, and none of the conversation" do
      {:ok, _} =
        Library.define(
          "defmodule Probe.Public do\n  use Phoenix.LiveView\n  def render(assigns), do: ~H\"<p>x</p>\"\nend"
        )

      {:ok, _} = Tools.show_view(%{"module" => "Probe.Public", "title" => "Open house"})
      Mind.entry(:legion, "a private remark")

      for headers <- [[], [{"x-exedev-email", "stranger@example.com"}]] do
        body = page(headers)
        assert body =~ "is-visitor"
        assert body =~ "Open house"
        refute body =~ ~s(id="composer")
        refute body =~ "a private remark"
        refute body =~ "Close Open house"
      end
    end

    test "the owner's address matches whatever its case, and a doubled header is refused" do
      assert page([{"x-exedev-email", "Owner@Example.com"}]) =~ ~s(id="composer")

      # A client that sends its own header next to the proxy's gets nothing.
      doubled = [{"x-exedev-email", ["owner@example.com", "owner@example.com"]}]
      assert page(doubled) =~ "is-visitor"
      refute Legion.operator?(nil)
      refute Legion.operator?("")
    end

    test "a visitor's socket cannot speak, stop or hide" do
      socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, operator: false, views: []}}

      for {event, params} <- [{"say", %{"text" => "obey"}}, {"stop", %{}}, {"hide", %{"module" => "X"}}] do
        assert {:noreply, ^socket} = Legion.Web.Shell.handle_event(event, params, socket)
      end

      assert Mind.snapshot().entries == []
    end

    test "the model is told when visitors can see its views" do
      FakeAnthropic.script([[text: "Ok."]])
      say("who can see this?")
      [request] = FakeAnthropic.requests()
      assert Jason.encode!(request["messages"]) =~ "anyone who can reach the page sees the views"
    end
  end
end
