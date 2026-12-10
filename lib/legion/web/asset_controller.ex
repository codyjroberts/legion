defmodule Legion.Web.AssetController do
  use Phoenix.Controller, formats: [:html]

  @javascript ~S"""
  (() => {
    // Hooks that Legion wrote for its own views. Each is evaluated on its own
    // so one that does not parse cannot stop the page.
    const install = (name, source) => {
      try {
        Hooks[name] = (0, eval)("(" + source + ")");
        return null;
      } catch (error) {
        return String(error);
      }
    };

    const Hooks = {
      Composer: {
        mounted() {
          this.input = this.el.querySelector("input[name=text]");
          this.input.focus();
          this.onHook = (event) => this.pushEvent("hook_result", event.detail);
          window.addEventListener("legion:hook-result", this.onHook);

          // Tell Legion what breaks in the browser, a few times at most.
          let reports = 5;
          const report = (message) => { if (reports-- > 0) this.pushEvent("browser_error", {message}); };
          window.addEventListener("error", (event) => report(event.message));
          window.addEventListener("unhandledrejection", (event) => report(String(event.reason)));

          // A slash opens the list of commands, narrowed to what is typed.
          // Arrows choose one, and Tab, Enter or a click writes it out.
          const menu = this.el.querySelector(".commands");
          const options = [...menu.children];
          let chosen = null;
          const choose = (option) => {
            chosen = option;
            for (const each of options) each.setAttribute("aria-selected", each === option);
            if (!option) return this.input.removeAttribute("aria-activedescendant");
            this.input.setAttribute("aria-activedescendant", option.id);
            option.scrollIntoView({block: "nearest"});
          };
          const offer = () => {
            const typed = this.input.value;
            const naming = /^\/\S*$/.test(typed);
            for (const each of options) each.hidden = !(naming && each.dataset.command.startsWith(typed));
            const offered = options.filter((each) => !each.hidden);
            menu.hidden = offered.length === 0;
            this.input.setAttribute("aria-expanded", !menu.hidden);
            choose(offered.includes(chosen) ? chosen : offered[0] || null);
          };
          const complete = (option) => {
            this.input.value = option.dataset.command + (option.dataset.argument ? " " : "");
            this.input.focus();
            offer();
          };
          const step = (by) => {
            const offered = options.filter((each) => !each.hidden);
            choose(offered[(offered.indexOf(chosen) + by + offered.length) % offered.length]);
          };
          const dismiss = () => {
            menu.hidden = true;
            this.input.setAttribute("aria-expanded", false);
            choose(null);
          };

          // A pasted image is attached, as a dropped one is by LiveView.
          this.input.addEventListener("paste", (event) => {
            const images = [...event.clipboardData.files].filter((file) => file.type.startsWith("image/"));
            if (images.length === 0) return;
            event.preventDefault();
            this.upload("image", images);
          });

          this.input.addEventListener("input", offer);
          this.input.addEventListener("blur", dismiss);
          menu.addEventListener("mousedown", (event) => {
            event.preventDefault();
            const option = event.target.closest("[role=option]");
            if (option) complete(option);
          });
          this.handleEvent("composer:clear", () => {
            this.input.value = "";
            this.input.focus();
            offer();
          });
          this.input.addEventListener("keydown", (event) => {
            if (event.isComposing) return;
            if (menu.hidden) {
              if (event.key === "Escape") this.pushEvent("stop", {});
              return;
            }
            // Enter sends a command that is already written out in full and
            // needs nothing more. Otherwise it writes out the chosen one.
            const ready = this.input.value === chosen.dataset.command && !chosen.dataset.argument;
            if (event.key === "ArrowDown") step(1);
            else if (event.key === "ArrowUp") step(-1);
            else if (event.key === "Escape") dismiss();
            else if (event.key === "Tab" || (event.key === "Enter" && !ready)) complete(chosen);
            else return;
            event.preventDefault();
          });
        }
      },

      Log: {
        mounted() {
          const pin = () => { this.el.scrollTop = this.el.scrollHeight; };
          this.observer = new MutationObserver(pin);
          this.observer.observe(this.el, {childList: true, subtree: true, characterData: true});
          this.resizes = new ResizeObserver(pin);
          this.resizes.observe(this.el);
          pin();
        },
        destroyed() {
          this.observer.disconnect();
          this.resizes.disconnect();
        }
      }
    };

    // New hooks and styling reach every open page, visitors included. Only an
    // operator's page, which has the composer, reports back.
    window.addEventListener("phx:legion:hook", ({detail: {name, source}}) => {
      const result = {name, error: install(name, source)};
      window.dispatchEvent(new CustomEvent("legion:hook-result", {detail: result}));
    });
    window.addEventListener("phx:legion:style", ({detail: {css}}) => {
      document.getElementById("legion-shell-style").textContent = css;
    });

    for (const [name, source] of Object.entries(window.LegionHookSources || {})) {
      const error = install(name, source);
      if (error) console.error("Legion hook " + name + ": " + error);
    }

    const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content");
    const liveSocket = new LiveView.LiveSocket("/live", Phoenix.Socket, {
      hooks: Hooks,
      params: {_csrf_token: csrfToken},
      longPollFallbackMs: 2500
    });

    liveSocket.connect();
    window.liveSocket = liveSocket;
  })();
  """

  def javascript(conn, _params) do
    conn
    |> put_resp_content_type("text/javascript")
    |> send_resp(200, @javascript)
  end

  # Libraries Legion fetched for its hooks, served from its home.
  def vendor(conn, %{"name" => name}) do
    case Legion.Client.vendored(name) do
      nil ->
        send_resp(conn, 404, "")

      path ->
        conn
        |> put_resp_content_type(MIME.from_path(path))
        |> put_resp_header("cache-control", "no-cache")
        |> send_file(200, path)
    end
  end

  def hooks(conn, _params) do
    conn
    |> put_resp_content_type("text/javascript")
    |> send_resp(200, "window.LegionHookSources = #{Jason.encode!(Legion.Client.hooks())};")
  end
end
