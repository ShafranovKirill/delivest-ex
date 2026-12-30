defmodule DelivestWeb.BranchSwitcher do
  use DelivestWeb, :html

  attr :franchise_name, :string, default: nil
  attr :branch_name, :string, required: true

  def branch_label(assigns) do
    franchise_name = String.trim(assigns.franchise_name || "")
    assigns = assign(assigns, :franchise_name, franchise_name)

    ~H"""
    <span
      class="staff-branch-label"
      title={Enum.join(Enum.reject([@franchise_name, @branch_name], &(&1 == "")), " · ")}
    >
      <span :if={@franchise_name != ""} class="staff-franchise-name">{@franchise_name}</span>
      <span class="staff-branch-name">{@branch_name}</span>
    </span>
    """
  end

  attr :current_branch, :map, default: nil
  attr :branches, :list, default: []
  attr :franchise_name, :string, default: nil
  attr :section, :string, default: nil
  attr :from, :string, default: nil
  attr :aggregate, :boolean, default: false
  attr :aggregate_label, :string, default: nil

  def branch_switcher(assigns) do
    source = assigns.from || "/staff/dashboard"

    branch_links =
      Enum.map(assigns.branches, fn branch ->
        transition = DelivestWeb.StaffBranchPath.transition(source, {:branch, branch.slug})
        {branch, switch_path(branch.id, source, transition), switch_label(transition)}
      end)

    assigns =
      assign(assigns,
        branch_links: branch_links,
        scope_label:
          if(assigns.current_branch,
            do: assigns.current_branch.name,
            else:
              if(assigns.aggregate,
                do: assigns.aggregate_label || gettext("All accessible branches"),
                else: gettext("Network")
              )
          )
      )

    ~H"""
    <.link
      :if={length(@branches) <= 1}
      id="header-branch-static"
      href={~p"/staff"}
      class="staff-branch-static"
    >
      <img src={~p"/images/admin/logo-gray.svg"} alt="" class="staff-branch-mark" />
      <.branch_label
        franchise_name={@franchise_name}
        branch_name={if @branches == [], do: @scope_label, else: hd(@branches).name}
      />
    </.link>
    <details
      :if={length(@branches) > 1}
      id="header-branch"
      phx-mounted={JS.ignore_attributes(["open"])}
      class="staff-branch-switcher"
    >
      <summary
        aria-label={@scope_label}
        aria-haspopup="dialog"
        aria-expanded="false"
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
        aria-controls="header-branch-menu"
        title={@scope_label}
        class="staff-branch-trigger"
      >
        <img src={~p"/images/admin/logo-gray.svg"} alt="" class="staff-branch-mark" />
        <.branch_label franchise_name={@franchise_name} branch_name={@scope_label} />
        <.icon
          name="hero-chevron-up-down"
          class="ml-auto size-4 shrink-0 staff-muted"
        />
      </summary>

      <div
        id="header-branch-menu"
        data-slot="popover-content"
        phx-hook=".BranchFilter"
        data-module="/assets/js/staff_menus.js"
        role="dialog"
        aria-label={gettext("Choose a branch")}
        class="staff-branch-menu max-[719px]:left-2"
      >
        <ul class="staff-branch-options">
          <li :for={{branch, path, label} <- @branch_links}>
            <.link
              id={"header-branch-#{branch.id}"}
              data-branch-option={branch.name}
              href={path}
              aria-current={@current_branch && @current_branch.id == branch.id && "true"}
              class={[
                "staff-dropdown-item",
                @current_branch && @current_branch.id == branch.id && "staff-menu-active"
              ]}
            >
              <.icon name="hero-building-storefront" class="size-4 shrink-0 staff-muted" />
              <span class="min-w-0 flex-1 truncate">{branch.name}</span>
              <span :if={label} class="staff-branch-fallback">· {label}</span>
              <.icon
                :if={@current_branch && @current_branch.id == branch.id}
                name="hero-check"
                class="ml-auto size-4 shrink-0"
              />
            </.link>
          </li>
        </ul>
      </div>
    </details>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".BranchFilter">
      export default {
        mounted() {
          this.details = this.el.closest("details")
          this.trigger = this.details.querySelector("summary")
          this.onToggle = async () => {
            this.trigger.setAttribute("aria-expanded", String(this.details.open))
            this.stopPositioning?.()
            this.stopPositioning = null
            if (!this.details.open) return
            try {
              const { positionStaffMenu } = await import(this.el.dataset.module)
              if (this.el.isConnected && this.details.open && !this.stopPositioning) {
                this.stopPositioning = positionStaffMenu(this.trigger, this.el, "branch")
              }
            } catch { /* Native details and authorized branch links remain usable. */ }
          }
          this.onKeyDown = (event) => {
            if (event.defaultPrevented) return
            if (event.target === this.trigger && (event.key === " " || event.key === "Enter")) {
              event.preventDefault()
              if (!event.repeat) this.details.open = !this.details.open
              return
            }
            if (['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) {
              this.details.open = true
              const items = [...this.el.querySelectorAll('a[href]')].filter(el => el.getClientRects().length)
              const index = items.indexOf(document.activeElement)
              const next = event.key === 'Home' ? 0 : event.key === 'End' ? items.length - 1 : index < 0 ? (event.key === 'ArrowUp' ? items.length - 1 : 0) : (index + (event.key === 'ArrowUp' ? -1 : 1) + items.length) % items.length
              items[next]?.focus()
              event.preventDefault()
              return
            }
            if (event.key !== "Escape" || !this.details.open) return
            this.details.open = false
            this.details.querySelector("summary").focus()
            event.preventDefault()
          }
          this.onOutsideClick = (event) => {
            if (this.details.open && !this.details.contains(event.target)) this.details.open = false
          }
          this.details.addEventListener("keydown", this.onKeyDown)
          document.addEventListener("click", this.onOutsideClick)
          this.details.addEventListener("toggle", this.onToggle)
          this.onToggle()
        },
        destroyed() {
          this.details.removeEventListener("keydown", this.onKeyDown)
          document.removeEventListener("click", this.onOutsideClick)
          this.details.removeEventListener("toggle", this.onToggle)
          this.stopPositioning?.()
        }
      }
    </script>
    """
  end

  defp switch_path(id, source, {:ok, _}),
    do: ~p"/staff/branches/select/#{id}?#{%{from: source}}"

  defp switch_path(id, source, {:fallback, _}),
    do: ~p"/staff/branches/select/#{id}?#{%{from: source, fallback: "overview"}}"

  defp switch_path(id, _source, _), do: ~p"/staff/branches/select/#{id}?#{%{to: "/dashboard"}}"

  defp switch_label({:fallback, %{label: label}}), do: label
  defp switch_label({:ok, _}), do: nil
  defp switch_label(_), do: gettext("Overview of the branch")
end
