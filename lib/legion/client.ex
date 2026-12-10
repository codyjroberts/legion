defmodule Legion.Client do
  @moduledoc """
  What Legion has written for the browser: JavaScript hooks that its views
  attach with `phx-hook`, and one stylesheet laid over the shell's own. Both
  are plain files under the home directory, served with the page and pushed
  to open pages when they change.
  """

  @reserved ~w(Composer Log)

  def put_hook(name, source) do
    cond do
      name in @reserved -> {:error, "#{name} is one of the shell's own hooks. Choose another name."}
      not Regex.match?(~r/^[A-Z][A-Za-z0-9]*$/, name) -> {:error, "Name a hook in CamelCase, such as Sparkline."}
      true -> write(Path.join("hooks", name <> ".js"), source)
    end
  end

  def hooks do
    for path <- Path.wildcard(Path.join(Legion.home(), "hooks/*.js")), into: %{} do
      {Path.basename(path, ".js"), File.read!(path)}
    end
  end

  def put_style(css) do
    if css =~ ~r/<\/style/i,
      do: {:error, "Send CSS only, with no style tags."},
      else: write("shell.css", css)
  end

  def style do
    case File.read(Path.join(Legion.home(), "shell.css")) do
      {:ok, css} -> css
      {:error, _} -> ""
    end
  end

  @doc """
  Fetches a browser library once and keeps it in the home, where the page
  serves it at `/vendor/<name>`. Returns that path.
  """
  def vendor(name, url) do
    with true <-
           Regex.match?(~r/^[A-Za-z0-9][A-Za-z0-9._-]*$/, name) or
             {:error, "Name the file plainly, such as three.module.js."},
         {:ok, %{status: 200, body: body}} <-
           Req.get(url, decode_body: false, compressed: true, receive_timeout: 30_000) do
      write(Path.join("vendor", name), body)
      {:ok, "/vendor/" <> name}
    else
      {:ok, %{status: status}} -> {:error, "#{url} answered #{status}."}
      {:error, why} when is_binary(why) -> {:error, why}
      {:error, why} -> {:error, "#{url} could not be fetched: #{Exception.message(why)}"}
    end
  end

  @doc "Where a vendored file is kept, or nil if there is none by that name."
  def vendored(name) do
    path = Path.join([Legion.home(), "vendor", Path.basename(name)])
    if File.regular?(path), do: path
  end

  def reset do
    File.rm_rf!(Path.join(Legion.home(), "vendor"))
    File.rm_rf!(Path.join(Legion.home(), "hooks"))
    File.rm(Path.join(Legion.home(), "shell.css"))
    :ok
  end

  defp write(relative, content) do
    path = Path.join(Legion.home(), relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end
end
