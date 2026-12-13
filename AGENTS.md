# AGENTS.md

Guidance for coding agents changing Legion. The [README](README.md) says what Legion is and how to run it, and [DEPLOY.md](DEPLOY.md) covers deployment. This file covers the kernel.

If you were asked to deploy, install or set up Legion on a VM, and not to change it, stop reading here and follow [DEPLOY.md](DEPLOY.md) from its first step.

## Working on it

```bash
mix deps.get
mix test                 # needs no key and no network
mix format
mix run --no-halt        # runs from the checkout, with ANTHROPIC_API_KEY or OPENAI_API_KEY set
```

Legion needs Elixir 1.20 or later. `config/runtime.exs` is the only configuration: it reads every setting from the environment at boot, the same way under Mix and in a release, and each setting is explained there. In the test environment it points Legion at a scripted stand-in for the model, started by `test/test_helper.exs`, and at a throwaway home.

Work test-first. Keep the code formatted and free of compiler warnings.

## Layout

The kernel is small and fixed: one module per file under `lib/`. Everything a running Legion becomes lives outside the repository, in its home (`LEGION_HOME`, by default `.legion/`).

- `Legion` — home paths, who counts as an operator, and `attempt/2`, which runs generated code in its own process with a timeout.
- `Legion.Application` — the `rest_for_one` supervision tree. `Legion.Hive` supervises generated processes, and `Legion.Mind` follows it so that both restart together.
- `Legion.Mind` — the one stateful GenServer: the conversation, what is waiting to be said, the views on the page and the supervised processes. It checkpoints to `state.etf` in the home.
- `Legion.Turn` — one answer to one message: stream from the model, run its tool calls, repeat until it replies with text alone.
- `Legion.Tools` — the tools the model has.
- `Legion.Prompt` — the fixed system prompt, and the `<legion_state>` block added to each message. When `LEGION_ABOUT` names a file, such as `deploy/exe.md`, the prompt ends with what it says about the machine Legion is installed on.
- `Legion.Model` — which model is in use, and how one is chosen when none is named.
- `Legion.Library` — the modules Legion has written: compiled into the VM and saved as source in the home.
- `Legion.Checks`, `Legion.Notes`, `Legion.History`, `Legion.Saves`, `Legion.Crashes` — the checks generated modules export, the notes kept between conversations, the git history of the home, named copies of the home, and crash reports from generated code.
- `Legion.Client` — the JavaScript hooks, vendored browser libraries and stylesheet Legion has written.
- `Legion.Peers`, `Legion.PubSub.Local` — joining other Legions over Erlang distribution, and the adapter that keeps `Legion.PubSub` inside one Legion while `Legion.Shared` reaches them all.
- `Legion.Relay` — the one way out for a Legion deployed with no network: a relay, run from the same release, that passes model requests and nothing else to a gateway.
- `Legion.Upgrade` — rebuilds the kernel and loads it into the running VM.
- `Legion.Web.*` — the Phoenix plumbing. `Shell` is the page, one LiveView. `AssetController` holds the page's only JavaScript. `priv/static/legion.css` is its stylesheet.

## Invariants

The test suite covers these. Keep them true.

- **The kernel stays alive.** No capability needs a VM restart, and the kernel itself is upgraded in place. A new key in `Legion.Mind`'s state needs a default in `blank/0`, because `code_change/3` merges the running state onto it.
- **A failed compile changes nothing.** The version that was running keeps running, and the error goes back to the model.
- **A view cannot break the page.** `show_view` exercises a view before showing it, and the shell mounts views only once connected.
- **Generated code cannot take the kernel's names.** `Library.define/1` refuses `Legion.*` and any module that exists outside the library. This guards against accidents, not malice: generated code is unsandboxed Elixir.
- **Visitors can only look.** With `LEGION_OWNERS` set, anyone else sees what Legion built and nothing more, and the shell ignores every event from their socket.
- **Stopping is total.** Escape, `/clear` and `/reset` kill the turn and anything it started. Words or a commit from a stopped turn are ignored.
- **What belongs to the person outlasts a reset.** The off switch, the chosen model, the daily allowance of self-started turns and the first-build flag survive `/reset` and `/load`.
- **A turn cannot start another.** An event that arrives during a turn waits for the next message.
- **Joining shares nothing by accident.** A Legion joins others only when started as a distributed node, and only those holding its cookie. `Legion.PubSub` never leaves the node: what crosses goes on `Legion.Shared` or through an explicit remote call.
- **The page can always be reached.** `/?plain` loads the shell without Legion's own stylesheet or hooks.
- **A blank home is a blank canvas.** Nothing Legion becomes is stored anywhere else.

## The prompt is a contract

`Legion.Prompt` tells the model what generated code may rely on: the tools, the libraries available, `Legion.data_dir/0`, how views and hooks are mounted, and the shell's markup and class names. Change any of those and you change the prompt in the same commit.

The prompt describes Legion as a system and addresses the model only as the engineer working inside it. Keep it that way. It never varies between messages, so that the provider can cache it: anything that changes belongs in `<legion_state>`.

There is no tool registry. The model reuses code because `<legion_state>` lists every library module with its purpose and functions. Keep that listing accurate and cheap.
