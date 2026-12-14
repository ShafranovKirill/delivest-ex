defmodule DelivestWeb.CommandPalette do
  use DelivestWeb, :html

  attr :icon_only, :boolean, default: false

  def command_palette_trigger(assigns) do
    ~H"""
    <button
      id="command-palette-trigger"
      type="button"
      phx-click={JS.dispatch("command-palette:open")}
      class={["staff-button staff-command-trigger", @icon_only && "staff-icon-button"]}
      aria-haspopup="dialog"
      aria-controls="command-palette"
      aria-label={gettext("Search")}
      title={gettext("Search")}
    >
      <.icon name="hero-magnifying-glass" class="size-5" />
      <span :if={!@icon_only} class="staff-search-label hidden sm:inline">{gettext("Search")}</span>
      <kbd
        id="command-palette-shortcut"
        phx-update="ignore"
        class={if @icon_only, do: "hidden", else: "staff-kbd ml-auto hidden sm:inline-flex"}
      >Ctrl K</kbd>
    </button>
    """
  end

  attr :query, :string, required: true
  attr :groups, :list, required: true
  attr :scope_branch, :any, default: nil
  attr :return_source, :string, default: nil

  def command_palette(assigns) do
    ~H"""
    <dialog
      id="command-palette"
      phx-hook=".CommandPalette"
      phx-mounted={JS.ignore_attributes(["open", "data-enhanced"])}
      data-slot="dialog-content"
      class="staff-command-dialog group/command-dialog"
      data-module={~p"/assets/js/staff_command.js"}
      data-empty={gettext("Nothing found")}
      data-close={gettext("Close")}
      aria-label={gettext("Search")}
    >
      <div id="command-widget" phx-update="ignore"></div>
      <div id="command-fallback" class="group-data-[enhanced]/command-dialog:hidden">
        <.form for={nil} id="command-palette-form" phx-change="command_search" class="p-2">
          <input
            id="command-query-source"
            type="search"
            name="query"
            value={@query}
            phx-debounce="200"
            autocomplete="off"
            placeholder={gettext("Pages, orders, clients, products")}
            aria-label={gettext("Search")}
            class="staff-input w-full"
          />
        </.form>
        <div class="max-h-72 overflow-y-auto p-2" data-query={@query}>
          <div :for={group <- @groups} data-command-group={group.id} data-label={group.label}>
            <p class="px-2 text-sm staff-muted">{group.label}</p>
            <.link
              :for={item <- group.items}
              id={"command-source-#{item.id}"}
              navigate={
                if(group.id == :pages,
                  do:
                    DelivestWeb.StaffBranchPath.contextual_navigation_path(
                      item.path,
                      @scope_branch,
                      @return_source
                    ),
                  else: item.path
                )
              }
              data-command-item={item.id}
              class="flex items-center gap-2 rounded-field p-2 hover:bg-base-200"
            >
              <.icon name={item.icon} class="size-5 shrink-0 text-base-content/60" />
              <span data-label>{item.label}</span>
              <span :if={item.hint} data-hint class="ml-auto text-sm staff-muted">{item.hint}</span>
            </.link>
          </div>
          <p :if={@groups == []} class="p-6 text-center text-sm staff-muted">
            {gettext("Nothing found")}
          </p>
        </div>
        <button type="button" class="staff-button staff-button-ghost" data-command-close>
          {gettext("Close")}
        </button>
      </div>
    </dialog>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".CommandPalette">
      export default {
        mounted() {
          this.onShortcut = (event) => {
            if ((event.metaKey || event.ctrlKey) && event.code === "KeyK") {
              event.preventDefault()
              this.open()
            }
          }
          this.onOpen = () => this.open()
          window.addEventListener("keydown", this.onShortcut)
          window.addEventListener("command-palette:open", this.onOpen)
          this.el.addEventListener("click", event => {
            if (event.target === this.el || event.target.closest("[data-command-close], [data-command-item]")) this.el.close()
          })
          this.el.addEventListener("close", () => {
            document.documentElement.classList.remove("staff-command-open")
            this.release()
          })
          if (/Mac|iPhone|iPad/.test(navigator.platform))
            document.getElementById("command-palette-shortcut").textContent = "⌘K"
        },
        updated() {
          this.widget?.update()
        },
        destroyed() {
          clearTimeout(this.searchTimer)
          window.removeEventListener("keydown", this.onShortcut)
          window.removeEventListener("command-palette:open", this.onOpen)
          document.documentElement.classList.remove("staff-command-open")
          this.release()
        },
        release() {
          this.widget?.unmount()
          this.widget = null
          this.el.removeAttribute("data-enhanced")
        },
        async open() {
          if (!this.el.open) this.el.showModal()
          document.documentElement.classList.add("staff-command-open")
          const input = this.el.querySelector("[cmdk-input]") || this.el.querySelector("[name=query]")
          input.select()
          if (this.widget) return
          try {
            const {mountCommand} = await import(this.el.dataset.module)
            if (this.widget || !this.el.isConnected || !this.el.open) return
            this.widget = mountCommand(this.el, query => {
              clearTimeout(this.searchTimer)
              this.searchTimer = setTimeout(() => this.pushEvent("command_search", {query}), 200)
            })
            this.el.setAttribute("data-enhanced", "")
          } catch {
            // The server-rendered form and authorized navigation links remain available.
          }
        }
      }
    </script>
    """
  end
end
