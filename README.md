# Legion

**Use at your own risk.** Legion is unsafe, untested, and probably
irresponsible. It writes code and runs it with no sandbox, with full access to
the machine it is on.

Legion is a silly vibe-coded experiment in self-evolving software.
It starts as nothing and becomes something at runtime. Legion writes
Elixir modules, compiles them into itself while it runs, and
presents working interfaces on the page as it builds them. It's self
evolving software that doesn't require a reboot.

The idea comes from Joe Armstrong's
[universal server](https://joearms.github.io/published/2013-11-21-My-favorite-erlang-program.html):
a process that does nothing until it is told what to become.

Legion borrows that and does it a bit differently. The universal server is one
process that becomes whatever function it is given. Legion is an entire system
with a small fixed kernel that never changes shape. You tell it
what to become in plain language, a model writes the code, and it goes on
becoming more for as long as it runs, keeping everything it has become on disk.

Everything Legion builds is kept in it's own home directory. It was written with a persistent disk
in mind.

## What can I do with this thing?

I dunno, how about a simulated OS with an autopilot software factory?

![A desktop that Legion built inside itself, with a code browser open beside a kanban board](docs/legion-os.png)

Everything in that picture was built by Legion, inside Legion, from a
conversation.

## Run it on your own machine

You need Elixir 1.20 or later and a key for a model. Build the production
release once, then start it.

```bash
MIX_ENV=prod mix deps.get --only prod
MIX_ENV=prod mix release
ANTHROPIC_API_KEY=... _build/prod/rel/legion/bin/legion start
```

Open <http://127.0.0.1:4000/>. Legion keeps its home in `.legion` in the folder
you start it from; set `LEGION_HOME` to keep it somewhere else.

`OPENAI_API_KEY` works in place of `ANTHROPIC_API_KEY`. There is no model to
configure: when it boots, Legion picks a good one from what it can reach and
prints which. You can still choose your own, with `LEGION_MODEL` at start or
`/model PROVIDER:MODEL` while it runs.

## Run it on an exe.dev VM

Legion works great on a persistent exe VM. It sits behind exe.dev's sign-in,
so only you can talk to it. Shelley, the VM's own coding agent, sets
everything up from [DEPLOY.md](DEPLOY.md), which is written for it. Click the
button, or run the command below it.

[![Deploy on exe.dev](https://raw.githubusercontent.com/boldsoftware/exe.dev/main/assets/buttons/deploy-on-exe-dev.png)](https://exe.dev/new?repo=https://github.com/codyjroberts/legion)

```bash
ssh exe.dev new --name=YOUR-NAME \
  --prompt="Clone https://github.com/codyjroberts/legion to ~/legion, follow DEPLOY.md for the standard exe.dev install, and verify the service before reporting back."
```

Put a name of your own in place of `YOUR-NAME`: VM names are unique across
exe.dev, and yours becomes the address. When Shelley reports back, open
`https://YOUR-NAME.exe.xyz/`.

Give Legion a VM of its own, with only the integrations you are willing to
hand it. Legion runs the code it writes with no sandbox: exe.dev's sign-in and
the owner-only message box decide who can give it orders, not what that code
can reach. Shelley asks before it installs whether you want Legion open to
the internet, which is the default, limited to exe.dev's integrations, or
boxed in with nothing but the model, and tells you what each costs.

There is no key to supply and no model to configure. Every exe.dev account has
an `llm` integration attached to all of its VMs, and when Legion boots it
picks a good model from what that serves. You can still choose your own at any
time with `/model PROVIDER:MODEL`. To run Legion on a key of your own instead,
put it behind an integration with `ssh exe.dev integrations add anthropic --key=-`
and add `--integration=anthropic` to the command above.

## Using it

Type what you want. Legion puts the smallest version you can really use on the
page first, then grows it one working release at a time, so you can use each
while it builds the next. It keeps what it builds in its home, so it is still
there after a restart.

You can keep typing while Legion is working. Messages you send in the
meantime queue up above the message box, and Legion gets them all as soon as
it finishes its current reply. To interrupt it, press Escape: the reply stops,
and Legion moves straight on to whatever you queued.

Paste an image into the message box, or drop one on it, to send it with your next
message. Legion sees the image and keeps the file, so it can use a picture you
give it in what it builds. It takes PNG, JPEG, GIF and WebP, up to four at a
time and 3.5 MB each.

The message box also takes a few commands. Type `/` to see them all, choose one
with the arrow keys, and press Tab or Enter to write it out.

| Command | What it does |
| --- | --- |
| `/model` | Shows which model Legion is thinking with. `/model openai:gpt-6.2-sol` switches to another, and `/model default` goes back. |
| `/upgrade` | Brings Legion up to the latest version. It fetches newer source from where it was cloned, rebuilds the kernel and loads it without a restart, then tells you what is new. It says so if you are already on the latest, and it leaves source you have changed yourself alone. If a dependency changed, Legion restarts itself once it has finished replying. |
| `/save NAME` | Keeps a whole copy of this Legion: what it built, its data and the conversation. |
| `/load NAME` | Brings a saved Legion back. The one it replaces is kept as `previous`. `/saves` lists them. |
| `/clear` | Forgets the conversation and keeps everything built. |
| `/reset` | Wipes everything Legion has built and returns to a blank page. |

To start afresh without losing what you have, type `/save my-os`, then
`/reset`. `/load my-os` brings it back whenever you like.

Legion also acts when you are not talking to it. If something it built
crashes, or its own code reports a problem, it starts a turn to look into it,
at most six times a day. Set `LEGION_WAKES` to change that number, or ask
Legion to. It keeps a git history of what it writes, in its home, so it can go
back to an earlier version of anything.

Legions that share a secret and a Tailscale network find each other and join
into one cluster, so that what one builds can call and hear what another has
built. [DEPLOY.md](DEPLOY.md) says how to set that up.

To bring a deployed Legion up to date, type `/upgrade`.

## Who can do what

The person named in `LEGION_OWNERS` is the operator and has the message box and
the conversation. While the site is private, nobody else can open it at all.

If you make the site public with `ssh exe.dev share set-public YOUR_VM`,
everyone else becomes a visitor. Visitors see what Legion has built and get no
message box and no conversation. Read "Making it public" in
[DEPLOY.md](DEPLOY.md) before you do this, because each view Legion builds
decides for itself what a visitor may do with it.

## More

- [DEPLOY.md](DEPLOY.md) has the setup steps for the VM's agent, what to check
  before making a site public, and how upgrades work.
- [AGENTS.md](AGENTS.md) describes the kernel's design for anyone changing it.
