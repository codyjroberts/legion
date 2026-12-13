import Config

# Legion is configured entirely at boot, the same way under `mix` and in a
# release.

env = fn name, default -> System.get_env(name) |> then(&if(&1 in [nil, ""], do: default, else: &1)) end

test? = config_env() == :test

home =
  if test?,
    do: Path.join(System.tmp_dir!(), "legion_test_#{System.unique_integer([:positive])}"),
    else: Path.expand(env.("LEGION_HOME", ".legion"))

# The name can recur from one test run to the next, and a home that kept an
# earlier run's state would make the suite depend on it.
if test?, do: File.rm_rf!(home)

port = if test?, do: 4997, else: String.to_integer(env.("LEGION_WEB_PORT", "4000"))

# Where the page is served: an address and the port above, or a Unix socket
# when LEGION_WEB_SOCKET names one, for a Legion that runs with no network.
{bind, port} =
  case env.("LEGION_WEB_SOCKET", nil) do
    nil ->
      {:ok, ip} = env.("LEGION_BIND", "127.0.0.1") |> String.to_charlist() |> :inet.parse_address()
      {ip, port}

    socket ->
      {{:local, socket}, 0}
  end

# The public host name when Legion sits behind a proxy, such as my-vm.exe.xyz.
host = env.("LEGION_HOST", nil)

# Who may talk to Legion. Empty means everyone who can reach it, which is
# right for localhost. Otherwise only these addresses, as the exe.dev proxy
# reports them, get the composer; everyone else sees only what Legion built.
owners =
  env.("LEGION_OWNERS", "")
  |> String.split(",")
  |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
  |> Enum.reject(&(&1 == ""))

# On a public host an empty list would hand the composer, and with it the
# machine, to anyone who can load the page.
if host && owners == [] do
  raise "LEGION_OWNERS must name who may talk to Legion when LEGION_HOST is set"
end

# Sessions and LiveView are signed with a secret that is made once per home.
secret_path = Path.join(home, "secret")

secret =
  case File.read(secret_path) do
    {:ok, secret} ->
      secret

    {:error, _} ->
      secret = :crypto.strong_rand_bytes(64) |> Base.encode64()
      File.mkdir_p!(home)
      File.touch!(secret_path)
      File.chmod!(secret_path, 0o600)
      File.write!(secret_path, secret)
      secret
  end

config :legion,
  home: home,
  owners: owners,
  # How many turns a day Legion may start by itself, and how long it lets
  # events gather before it does.
  wake_allowance: if(test?, do: 0, else: String.to_integer(env.("LEGION_WAKES", "6"))),
  wake_delay: if(test?, do: 10, else: 5_000),
  # Other Legions to join, as node names such as legion@other.example. Any on
  # the same Tailscale network are found without being named: see Legion.Peers.
  # A file saying what the model should know about the machine Legion is
  # installed on, such as deploy/exe.md. It is added to the fixed prompt.
  about: env.("LEGION_ABOUT", nil),
  peers:
    env.("LEGION_PEERS", "") |> String.split(",", trim: true) |> Enum.map(&(&1 |> String.trim() |> String.to_atom())),
  tailnet: not test?,
  # Unset, Legion chooses from what it can reach: see Legion.Model.choose/1.
  model: env.("LEGION_MODEL", nil)

config :legion, Legion.Web.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  check_origin: if(host, do: ["//" <> host], else: ["//127.0.0.1", "//localhost"]),
  http: [ip: bind, port: port],
  live_view: [signing_salt: "legion-live-view"],
  pubsub_server: Legion.PubSub,
  render_errors: [formats: [html: Legion.Web.ErrorHTML], layout: false],
  secret_key_base: secret,
  server: true,
  url: if(host, do: [host: host, scheme: "https", port: 443], else: [host: "127.0.0.1", port: port])

# Where the model's key comes from, in order:
#   1. ANTHROPIC_BASE_URL names a gateway that adds the key itself, such as an
#      exe.dev integration (https://llm.int.exe.xyz). Legion never holds a key.
#   2. ANTHROPIC_API_KEY in the environment.
base_url = env.("ANTHROPIC_BASE_URL", nil)

key =
  cond do
    test? ->
      "test-key"

    key = env.("ANTHROPIC_API_KEY", nil) ->
      key

    base_url ->
      "implicit"

    true ->
      nil
  end

if key, do: config(:req_llm, anthropic_api_key: key)

# OpenAI models are reached the same way: OPENAI_BASE_URL names a gateway
# that adds the credential, such as https://llm.int.exe.xyz/v1 with a ChatGPT
# subscription behind it, or OPENAI_API_KEY holds a key.
openai_url = env.("OPENAI_BASE_URL", nil)

cond do
  key = env.("OPENAI_API_KEY", nil) -> config :req_llm, openai_api_key: key
  openai_url -> config :req_llm, openai_api_key: "implicit"
  true -> :ok
end

# The providers Legion can reach, and how. Legion.Model chooses its first
# model from these and lays them under whatever model is chosen later.
anthropic_url = if test?, do: "http://127.0.0.1:4996", else: base_url
openai? = openai_url != nil or env.("OPENAI_API_KEY", nil) != nil
reach = fn url -> if url, do: [base_url: url], else: [] end
reachable = [{"anthropic", key != nil, anthropic_url}, {"openai", openai?, openai_url}]

config :legion, providers: for({name, true, url} <- reachable, into: %{}, do: {name, reach.(url)})
