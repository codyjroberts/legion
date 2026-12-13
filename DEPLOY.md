# Deploying Legion on an exe.dev VM

This page is written for the coding agent on an exe.dev VM whose owner has
asked for Legion to be set up there. Do every step below, in order, and check
each one before you go on. Ask the owner the one question under "Before you
start", and nothing else that you can find out yourself.

Legion runs as an Elixir release behind the exe.dev proxy. The proxy signs
people in and tells Legion who they are, and an exe.dev integration supplies
the model's key on the network, so the VM never holds one.

## Before you start: ask the owner how far to trust Legion

Legion writes code and runs it with no sandbox. Signing in decides who can
give Legion orders, not what that code can reach. Unless the owner has already
said which they want, tell them this in your own words and ask them to choose.
Wait for the answer.

| Choice | What Legion can reach | What it costs |
| --- | --- | --- |
| **Open**, the default | The whole internet, and every integration attached to the VM. | Nothing. Legion can fetch data, call any API and upgrade itself. The risk is that code Legion writes, or text it reads from the web, can send anything on the VM anywhere. |
| **Integrations only** | exe.dev's integrations, the model among them, and nothing else on the internet. | What Legion builds cannot call outside services or fetch browser libraries. `/upgrade` works only with source and dependencies already on the VM. Joining other Legions is off. |
| **Boxed in**, experimental | The model, and nothing else: not the internet, not the other integrations, not the rest of the VM. | All of the above, and updates are done by hand. The units are in `deploy/boxed/`, and have not yet been run end to end: see "A tighter deployment". |

Whichever they choose, name the integrations attached to this VM when you
ask, from step 1, because Legion can use each of them under the first two
choices. Only the owner can detach one.

For open and integrations only, carry on with the steps below. They need the
internet to fetch the toolchain and dependencies, so the network is closed
afterwards, in step 6. For boxed in, do steps 1 to 3, then "A tighter
deployment" in place of steps 4 to 6.

## 1. Find out where you are

exe.dev describes the VM to itself at `https://reflection.int.exe.xyz/`. Read
these four addresses and use the answers below. Never hard-code a host, a
port or an address.

| Address | What it gives you |
| --- | --- |
| `https://reflection.int.exe.xyz/` | `name`, the VM's name. Its public host is `NAME.exe.xyz`. |
| `https://reflection.int.exe.xyz/email` | `email`, the owner's exe.dev address. |
| `https://reflection.int.exe.xyz/default_port` | `default_port`, the port exe.dev sends the public host to. |
| `https://reflection.int.exe.xyz/integrations` | The integrations attached to this VM, each with a `name`, a `type` and help text. |

If reflection does not answer, ask the owner for their exe.dev address and
which integration serves their model. Never guess the address: it decides who
may give Legion orders.

The code Legion writes can use every integration attached to this VM. If the
list holds anything beyond `llm`, `reflection` and a model provider, such as a
GitHub repository, a payment service or another VM, tell the owner which
before you start Legion. Do not detach anything yourself.

## 2. Find a model Legion can reach

```bash
curl -s https://llm.int.exe.xyz/v1/models
```

If that lists at least one model, set `OPENAI_BASE_URL=https://llm.int.exe.xyz/v1`
in step 4 and go on to step 3. The gateway needs no key, and Legion picks its
model from that list when it boots. Do not assume any particular model is
there, and do not store a key.

Only if the gateway lists nothing, look for an Anthropic integration: type
`catalog` named for Anthropic, or type `http-proxy` whose help text names
`api.anthropic.com`. An integration named `NAME` is at
`https://NAME.int.exe.xyz`. Check it, with no key of your own:

```bash
curl -s https://NAME.int.exe.xyz/v1/messages \
  -H 'anthropic-version: 2023-06-01' -H 'content-type: application/json' \
  -d '{"model":"claude-opus-5-5","max_tokens":16,"messages":[{"role":"user","content":"hi"}]}'
```

A normal reply means it works: set `ANTHROPIC_BASE_URL=https://NAME.int.exe.xyz`
in step 4. If neither works, stop, and tell the owner that the VM has no
integration serving a model. From their own machine,
`ssh exe.dev integrations attach llm vm:NAME` fixes it.

## 3. Build Legion

1. The source belongs in `~/legion`. Clone
   `https://github.com/codyjroberts/legion` there if it is not there already.
2. Check the toolchain. `mix.exs` names the Elixir that Legion needs, and
   `elixir --version` shows what the VM has. The Elixir packaged with the
   default image is too old. Install a current pair with Elixir's own
   installer. Elixir 1.20.4 on Erlang/OTP 28.4 is one pair known to build; any
   pair that satisfies `mix.exs` will do.

   ```bash
   curl -fsSO https://elixir-lang.org/install.sh
   sh install.sh elixir@1.20.4 otp@28.4
   export PATH=$HOME/.elixir-install/installs/otp/28.4/bin:$HOME/.elixir-install/installs/elixir/1.20.4-otp-28/bin:$PATH
   elixir --version
   ```

3. Build the production release on this VM, from inside `~/legion`. A release
   built on another machine will not run here.

   ```bash
   mix local.hex --force && mix local.rebar --force
   MIX_ENV=prod mix deps.get --only prod
   MIX_ENV=prod mix release
   ```

   It ends by printing the path `_build/prod/rel/legion/bin/legion`.

## 4. Run it as a service

Copy `deploy/legion.service` to `/etc/systemd/system/legion.service` and edit
the copy.

- `User`: the user that owns `~/legion`, as `whoami` prints it. The service
  must be able to write to the checkout, because `/upgrade` rebuilds the
  release there.
- `WorkingDirectory`, `ExecStart`, `ExecStop`: the same paths under this
  user's home.
- `Environment`: exactly the settings in this table. Remove every other
  `Environment` line, and leave the commented lines about joining other
  Legions commented.

| Setting | Value |
| --- | --- |
| `PATH` | The two toolchain folders from step 3, then `/usr/local/bin:/usr/bin:/bin`. `/upgrade` needs `mix` to rebuild from source. |
| `LEGION_HOME` | A folder outside the checkout, such as `/home/USER/legion-home`. Everything Legion builds lives here. |
| `LEGION_WEB_PORT` | The `default_port` you read in step 1. |
| `LEGION_BIND` | `0.0.0.0`. The proxy reaches the VM over the network, not over loopback. |
| `LEGION_HOST` | The public host, `NAME.exe.xyz`. |
| `LEGION_OWNERS` | The owner's address from step 1, exactly as given. |
| `LEGION_ABOUT` | The path of the note you write below, such as `/home/USER/legion-about.md`. |
| `OPENAI_BASE_URL` | As worked out in step 2. Leave it out if it does not apply. |
| `ANTHROPIC_BASE_URL` | As worked out in step 2. Leave it out if it does not apply. |
| `LEGION_MODEL` | Leave it out unless the owner named a model. If they did, set it as `openai:ID` for an id the gateway lists, or `anthropic:ID`. |

Legion knows nothing about exe.dev unless it is told. `deploy/exe.md` is a
short note for the model about the service. Copy it out of the checkout, to
the path you gave `LEGION_ABOUT`, and add a few lines of your own at the end:
the VM's name and public address, which integrations are attached and what
each is for, and which of the three choices the owner made. Keep it under
forty lines, and put nothing secret in it. Legion reads it with every
request, so a later edit takes effect at once.

```bash
cp ~/legion/deploy/exe.md ~/legion-about.md
sudo systemctl daemon-reload && sudo systemctl enable --now legion
```

Leave the site private, and open no other route to the port. Legion believes
the proxy about who is signed in, so anything that reached the port directly
could claim to be the owner.

## 5. Check it and report

| Command | Expected |
| --- | --- |
| `systemctl is-active legion` | `active` |
| `systemctl is-enabled legion` | `enabled` |
| `journalctl -u legion -n 50 --no-pager` | No errors, and a line "Legion is waiting at https://NAME.exe.xyz/, using MODEL". |
| `curl -s http://127.0.0.1:PORT/ \| grep -c 'id="composer"'` | `0`. The page loads, without the message box, because you are not signed in as the owner. |

If you have a browser signed in as the owner, open `https://NAME.exe.xyz/`,
send "hello" and watch the reply arrive. Nothing else proves the whole path. A
request that sets the identity header by hand, or a call to the gateway, is
not that test.

Report to the owner: the address `https://NAME.exe.xyz/`, the model from the
startup line, the `LEGION_HOME` path, which of the three choices is in force,
any integrations you flagged in step 1, and anything you could not verify.
They can change the model at any time by typing `/model PROVIDER:MODEL` in
Legion.

## 6. Close the network, if the owner chose to

Skip this for the open install. For integrations only, the owner sets the VM's
egress policy from their own machine, because a VM cannot change its own:

```bash
ssh exe.dev egress NAME integrations    # and "all" to undo
```

Give them that command with the VM's name filled in. When they say it is
done, check it, and check that Legion still answers:

| Command | Expected |
| --- | --- |
| `curl -s -m 5 -o /dev/null -w '%{http_code}' https://example.com` | Fails or times out. |
| `curl -s -m 10 https://llm.int.exe.xyz/v1/models` | Still lists models. |
| `systemctl is-active legion` | `active` |

Do not report the install as restricted until the first check fails.

## Rules

- Leave the site private. Only the owner makes it public.
- Never put an API key in a file, a unit or the environment.
- Put no address in `LEGION_OWNERS` but the owner's.
- Change nothing outside `~/legion`, `LEGION_HOME`, the toolchain and
  Legion's units, plus `/opt/legion` and the two users when boxed in.

## When it goes wrong

| What you see | Cause and fix |
| --- | --- |
| `mix` refuses to run: "it has declared in its mix.exs file it supports only Elixir ~> …" | The Elixir on the `PATH` is too old. Install the pair in step 3 and put its folders first on the `PATH`. |
| `curl https://llm.int.exe.xyz/v1/models` returns an error or an empty list | No `llm` integration is attached, or nothing is behind it. The owner runs `ssh exe.dev integrations attach llm vm:NAME`. |
| The journal shows `eaddrinuse` | Something else holds the port. `sudo ss -ltnp \| grep :PORT` names it. Stop it, or ask the owner before using another port, because the proxy sends the public host to `default_port`. |
| The public address gives a gateway error | The service is down, `LEGION_WEB_PORT` is not `default_port`, or `LEGION_BIND` is `127.0.0.1`. Check each, then `sudo systemctl restart legion`. |
| The page loads and then fails to connect | `LEGION_HOST` is not exactly the public host. LiveView refuses any other origin. |
| The owner is signed in and sees no message box | `LEGION_OWNERS` does not match the address at `https://reflection.int.exe.xyz/email`. Fix it and restart. |
| `/upgrade` says "mix is not installed on this machine" | The unit has no `PATH` line naming the toolchain. Add it as in step 4 and restart. |

## A tighter deployment

Boxed in, Legion runs as its own user with no network at all and a read-only
system. Two doors lead out, and both are outside its reach to change.

- **The page.** Legion serves on a Unix socket, and `legion-web` carries the
  exe.dev proxy's requests to it.
- **The model.** `legion-relay` is `Legion.Relay`, run from the same release.
  It passes requests to list models and to run one, and nothing else, to the
  keyless gateway. `legion-model` gives Legion a local address for it.

This is experimental. The relay and the socket are tested, but the four units
together have not been run on a VM from this repository, so check every line
of the table at the end. It is also not a sandbox for generated code: Legion
can still change its own data and spend on the model. `/upgrade` cannot
rebuild, joining other Legions is off, and nothing Legion builds can call
out.

Do steps 1 to 3 first. The gateway must list a model in step 2, because the
relay speaks only to it. Then:

```bash
sudo apt-get install -y socat
sudo useradd --system --home-dir /var/lib/legion --shell /usr/sbin/nologin legion
sudo useradd --system --no-create-home --gid legion --shell /usr/sbin/nologin legion-relay

# The release, where Legion can read it and cannot change it.
sudo mkdir -p /opt/legion
sudo cp -a ~/legion/_build/prod/rel/legion /opt/legion/release
sudo chown -R root:root /opt/legion && sudo chmod -R go+rX /opt/legion

sudo cp ~/legion/deploy/boxed/*.service /etc/systemd/system/
```

Edit two of the copies. In `legion.service`, set `LEGION_HOST` to
`NAME.exe.xyz` and `LEGION_OWNERS` to the owner's address from step 1. In
`legion-web.service`, change `8000` to the `default_port` from step 1.

Leave Legion the note about where it runs, as in step 4, at
`/opt/legion/about.md`, and say in it that this Legion is boxed in.

```bash
sudo cp ~/legion/deploy/exe.md /opt/legion/about.md    # then add your lines
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now legion-relay legion-model legion legion-web
```

Check it. `IN` stands for `sudo nsenter -n -t $(systemctl show legion -p MainPID --value)`,
which runs a command with Legion's view of the network.

| Command | Expected |
| --- | --- |
| `systemctl is-active legion-relay legion-model legion legion-web` | `active`, four times. |
| `curl -s http://127.0.0.1:PORT/ \| grep -c 'id="composer"'` | `0`: the page loads, without the message box. |
| `IN curl -s -m 10 http://127.0.0.1:18000/v1/models` | Lists models: Legion reaches the model. |
| `IN curl -s -m 5 -o /dev/null -w '%{http_code}' https://example.com` | Fails: Legion reaches nothing else. |
| `IN curl -s -m 5 -o /dev/null -w '%{http_code}' https://reflection.int.exe.xyz/` | Fails: nor the other integrations. |
| `journalctl -u legion -n 20 --no-pager` | A line "Legion is waiting at https://NAME.exe.xyz/, using MODEL". |

Then report as in step 5. To update a boxed-in Legion, pull and rebuild in
`~/legion`, copy the release over `/opt/legion/release` as above, and
`sudo systemctl restart legion-relay legion`.

## Making it public

This part is the owner's. While the site is private, exe.dev lets in only the
people the VM is shared with, and of those only addresses in `LEGION_OWNERS`
may talk to Legion. `ssh exe.dev share set-public NAME` lets everyone else see
what Legion has built: they get no composer and no conversation, and Legion
ignores any attempt to speak, stop a turn or close a view. `set-private`
undoes it. Check the points below first.

- **Identity headers cannot be forged.** Legion trusts `X-ExeDev-Email`
  because the proxy sets it, and refuses a request that carries two. Send a
  request with that header from outside, without signing in, and check that
  you are still treated as a visitor: `curl -s -H 'X-ExeDev-Email: you@example.com'
  https://NAME.exe.xyz/ | grep -c 'id="composer"'` must print `0`. If it
  prints `1`, the proxy passes a client's own header through, and the site
  must stay private.
- **The port is reachable only through the proxy.** With `LEGION_BIND=0.0.0.0`
  anything that can reach the VM's port directly could set the header itself.
- **Live updates work.** The exe.dev documentation does not say whether
  WebSockets pass through the proxy. Legion falls back to long polling after
  2.5 seconds if they do not, so the page should work either way, a little
  more slowly.
- **Whether `127.0.0.1` is enough.** If the proxy does reach the VM over
  loopback, set `LEGION_BIND=127.0.0.1`, which closes the point above.

## Joining other Legions

Legions that can reach each other join into one Erlang cluster, so that what
one builds can call and hear what another has built. Each keeps its own
library, data, page and conversation.

exe.dev VMs are isolated from one another, so the usual way to connect them
is Tailscale, on every machine that runs a Legion. Then give each Legion
three settings in its service file, and restart it.

| Setting | Value |
| --- | --- |
| `RELEASE_DISTRIBUTION` | `name` |
| `RELEASE_NODE` | `legion@` followed by the machine's Tailscale name, such as `legion@my-vm.tailnet-name.ts.net` |
| `RELEASE_COOKIE` | One long random secret, the same on every Legion that should join. Generate it once with `openssl rand -hex 32`. |

Every half minute a Legion looks for a node called `legion` on each machine
online in its Tailscale network, and joins those that hold its cookie. No
list of peers is needed. Without Tailscale, name the others in `LEGION_PEERS`,
comma-separated, as `legion@host`: the hosts must reach each other on port
4369 and on Erlang's distribution ports.

The cookie is the only lock. A Legion that holds it can run any code on the
others, so share it only between Legions that belong to the same person, and
never let the distribution ports be reached from the public internet.
`Legion.Peers.list()` shows who has joined.

## Updating

Type `/upgrade` in the message box, or ask Legion to upgrade itself. It
fetches newer source into `~/legion`, by fast-forward only, rebuilds the
release, loads what changed, and reports in the conversation. If a newer
version came in, Legion then says what is new. Source that has commits or
edits of its own in the way is left untouched and built as it stands, and the
report says so: bring it up to date by hand with `git pull`. The same thing by hand:

```bash
cd ~/legion
MIX_ENV=prod mix release --overwrite
_build/prod/rel/legion/bin/legion rpc "IO.inspect(Legion.Upgrade.run())"
```

This prints the kernel modules it replaced. Nothing restarts, a turn in
progress carries on, and an open page keeps working. Reload the page to get a
changed stylesheet or script.

If a dependency changed, `/upgrade` fetches it, builds, and then exits once
the turn in progress is over, so that systemd starts Legion on the new build.
The by-hand route for that case is `MIX_ENV=prod mix deps.get --only prod`,
the build, and `sudo systemctl restart legion`. A change to Erlang or Elixir,
or to `config/runtime.exs` alone, always needs that restart by hand.
Everything Legion has become is in `LEGION_HOME` and comes back when it
starts. A restart ends any turn in progress.
