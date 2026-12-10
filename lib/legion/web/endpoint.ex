defmodule Legion.Web.Endpoint do
  use Phoenix.Endpoint, otp_app: :legion

  @session_options [
    store: :cookie,
    key: "_legion_live",
    signing_salt: "legion-session",
    same_site: "Lax"
  ]

  # The proxy's identity headers arrive as connect info, on both transports.
  @connect_info [:x_headers, session: @session_options]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: @connect_info],
    longpoll: [connect_info: @connect_info]

  plug Plug.Static, at: "/assets/phoenix", from: :phoenix, only: ~w(phoenix.js)
  plug Plug.Static, at: "/assets/phoenix_live_view", from: :phoenix_live_view, only: ~w(phoenix_live_view.js)
  plug Plug.Static, at: "/assets", from: :legion, only: ~w(legion.css)

  plug Plug.Session, @session_options
  plug Legion.Web.Router
end
