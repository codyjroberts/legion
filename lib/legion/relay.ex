defmodule Legion.Relay do
  @moduledoc """
  The one way out for a boxed-in Legion, which runs with no network of its own.

  The relay runs outside the box, from the same release, and listens on a Unix
  socket that the box can reach. It passes requests to list models and to run
  one, and nothing else, to a single gateway that adds the credential itself.
  Whatever Legion builds can therefore reach the model and no other address.
  `deploy/boxed/` holds the units that run it, and DEPLOY.md explains them.
  """
  @behaviour Plug

  import Plug.Conn

  @allowed [
    {"GET", "/v1/models"},
    {"POST", "/v1/responses"},
    {"POST", "/v1/chat/completions"},
    {"POST", "/v1/messages"}
  ]

  # Nothing else the box sends is passed on: no credentials, no cookies.
  @passed ~w(content-type accept anthropic-version anthropic-beta)

  @doc """
  Serves the relay until stopped: `bin/legion eval "Legion.Relay.run()"`.
  `LEGION_RELAY_SOCKET` is the socket to listen on, and `LEGION_RELAY_TO` the
  gateway, by default exe.dev's.
  """
  def run do
    {:ok, _} = Application.ensure_all_started(:bandit)
    {:ok, _} = Application.ensure_all_started(:req)

    socket = System.fetch_env!("LEGION_RELAY_SOCKET")
    to = System.get_env("LEGION_RELAY_TO", "https://llm.int.exe.xyz")
    File.rm(socket)

    {:ok, _} = Bandit.start_link(plug: {__MODULE__, to}, ip: {:local, socket}, port: 0)
    Process.sleep(:infinity)
  end

  @impl true
  def init(to), do: to

  @impl true
  def call(conn, to) do
    if {conn.method, conn.request_path} in @allowed, do: pass(conn, to), else: send_resp(conn, 404, "")
  end

  defp pass(conn, to) do
    {:ok, body, conn} = read_body(conn, length: 64_000_000)
    headers = for name <- @passed, value <- get_req_header(conn, name), do: {name, value}

    # The answer is passed back as it arrives, because the model streams it.
    into = fn {:data, data}, {request, response} ->
      conn = response.private[:conn] || open(conn, response)
      {:ok, conn} = chunk(conn, data)
      {:cont, {request, Req.Response.put_private(response, :conn, conn)}}
    end

    request = [
      method: conn.method,
      url: to <> conn.request_path,
      headers: headers,
      body: body,
      into: into,
      retry: false,
      redirect: false,
      receive_timeout: :timer.minutes(10)
    ]

    case Req.request(request) do
      {:ok, %{private: %{conn: conn}}} -> conn
      {:ok, response} -> send_resp(conn, response.status, "")
      {:error, error} -> send_resp(conn, 502, Exception.message(error))
    end
  end

  defp open(conn, response) do
    type = response |> Req.Response.get_header("content-type") |> List.first("application/octet-stream")
    conn |> put_resp_header("content-type", type) |> send_chunked(response.status)
  end
end
