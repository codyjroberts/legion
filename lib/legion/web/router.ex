defmodule Legion.Web.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :put_root_layout, html: {Legion.Web.Layouts, :root}
  end

  scope "/assets", Legion.Web do
    get "/app.js", AssetController, :javascript
    get "/hooks.js", AssetController, :hooks
  end

  scope "/vendor", Legion.Web do
    get "/:name", AssetController, :vendor
  end

  scope "/", Legion.Web do
    pipe_through :browser
    live "/", Shell
  end
end
