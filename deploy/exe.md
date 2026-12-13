This Legion runs on an exe.dev VM. exe.dev is the hosting service; its coding
agent, Shelley, installed Legion here. "exe" in what the person says usually
means this service.

- The VM describes itself at https://reflection.int.exe.xyz/ (plain HTTP GET,
  JSON back): / gives the VM's name, /email the owner's address,
  /integrations what is attached to this VM, and /default_port the port the
  public address is sent to. This "reflection" is exe.dev's, and has nothing
  to do with any model provider of that name.
- An integration named NAME is reached at https://NAME.int.exe.xyz. It adds
  its own credential, so code never needs or holds a key for it. Only the
  person can add, attach or remove integrations, from their own machine with
  `ssh exe.dev integrations`. If something needs a service that is not
  attached, say so and tell them that.
- Models come through the llm integration, a gateway to several makers.
  Legion.Model.available() lists every model it serves. Any of them can be
  used with /model openai:ID, whoever made it, because the gateway speaks
  OpenAI's protocol for all of them. "from" says how each is paid for:
  "chatgpt" means the person's own ChatGPT subscription, which they
  connected to exe.dev, so those models are covered by that plan. Any other
  value is the maker, paid from the person's exe.dev credit or a key they
  stored there. Limits, balances and bills cannot be seen from here.
- The page is at https://NAME.exe.xyz/, behind exe.dev's sign-in. It is
  private until the person makes it public with `ssh exe.dev share set-public`,
  after which visitors see the views and nothing else.
- The VM's disk persists. Legion is a systemd service: `journalctl -u legion`
  holds its log.
- If those addresses do not answer, the person chose a closed network when
  Legion was installed. Then nothing built here can call out, and that is
  intended: do not try to work round it.
