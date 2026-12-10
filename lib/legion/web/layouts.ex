defmodule Legion.Web.Layouts do
  use Phoenix.Component

  # `/?plain` loads the page without anything Legion wrote for the browser, in
  # case its stylesheet or a hook has made the page unusable.
  def root(assigns) do
    assigns = assign(assigns, :plain, assigns.conn.query_string =~ "plain")

    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <meta name="theme-color" content="#06070b" />
        <title>Legion</title>
        <link rel="stylesheet" href="/assets/legion.css" />
        <style id="legion-shell-style"><%= if !@plain, do: Phoenix.HTML.raw(Legion.Client.style()) %></style>
        <script :if={!@plain} defer src="/assets/hooks.js"></script>
        <script defer src="/assets/phoenix/phoenix.js"></script>
        <script defer src="/assets/phoenix_live_view/phoenix_live_view.js"></script>
        <script defer src="/assets/app.js"></script>
      </head>
      <body>
        {@inner_content}
      </body>
    </html>
    """
  end
end
