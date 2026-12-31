defmodule DelivestWeb.CoreComponents do
  @moduledoc """
  Provides core UI components.

  At first glance, this module may seem daunting, but its goal is to provide
  core building blocks for your application, such as tables, forms, and
  inputs. The components consist mostly of markup and are well-documented
  with doc strings and declarative assigns. You may customize and style
  them in any way you want, based on your application growth and needs.

  The staff component recipes use shadcn/ui design tokens and Tailwind CSS.
  Here are useful references:

    * [Tailwind CSS](https://tailwindcss.com) - the foundational framework
      we build on. You will use it for layout, sizing, flexbox, grid, and
      spacing.

    * [Lucide](https://lucide.dev) - see `icon/1` for usage.

    * [Phoenix.Component](https://phoenix-live-view.hexdocs.pm/Phoenix.Component.html) -
      the component system used by Phoenix. Some components, such as `<.link>`
      and `<.form>`, are defined there.

  """
  use Phoenix.Component
  use Gettext, backend: DelivestWeb.Gettext

  alias Phoenix.LiveView.JS

  @doc """
  Renders flash notices.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash
        id="welcome-back"
        kind={:info}
        phx-mounted={show("#welcome-back") |> JS.remove_attribute("hidden")}
        hidden
      >
        Welcome Back!
      </.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :staff_notice, :boolean, default: false
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
      role="alert"
      data-flash-kind={@staff_notice && to_string(@kind)}
      data-flash-message={@staff_notice && msg}
      class={[
        "staff-toast staff-toast-end z-50",
        if(@staff_notice, do: "staff-toast-bottom", else: "staff-toast-top")
      ]}
      {@rest}
    >
      <div class={[
        "staff-alert w-80 sm:w-96 max-w-80 sm:max-w-96 text-wrap",
        @kind == :info && "staff-alert-info",
        @kind == :error && "staff-alert-error"
      ]}>
        <.icon :if={@kind == :info} name="hero-information-circle" class="size-5 shrink-0" />
        <.icon :if={@kind == :error} name="hero-exclamation-circle" class="size-5 shrink-0" />
        <div>
          <p :if={@title} class="font-semibold">{@title}</p>
          <p>{msg}</p>
        </div>
        <div class="flex-1" />
        <button type="button" class="group self-start cursor-pointer" aria-label={gettext("close")}>
          <.icon name="hero-x-mark" class="size-5 opacity-40 group-hover:opacity-70" />
        </button>
      </div>
    </div>
    """
  end

  @doc """
  Renders a button with navigation support.

  ## Examples

      <.button>Send!</.button>
      <.button phx-click="go" variant="primary">Send!</.button>
      <.button navigate={~p"/"}>Home</.button>
  """
  attr :rest, :global,
    include:
      ~w(href navigate patch method download name value disabled form type target rel popovertarget popovertargetaction)

  attr :class, :any
  attr :variant, :string, values: ~w(primary outline danger icon)
  attr :busy, :boolean, default: false
  attr :label, :string, default: nil
  attr :type, :string, default: "submit"
  slot :inner_block, required: true

  def button(%{rest: rest} = assigns) do
    variants = %{
      "primary" => "staff-button-primary",
      "outline" => "staff-button-outline",
      "danger" => "staff-button-danger staff-button-danger-filled",
      # admin-ui-guard: specialized icon control keeps the shared ghost surface and accessible label.
      "icon" => "staff-button-ghost staff-icon-button"
    }

    custom = assigns[:class]

    custom_tokens =
      custom
      |> List.wrap()
      |> List.flatten()
      |> Enum.filter(&is_binary/1)
      |> Enum.flat_map(&String.split/1)

    # admin-ui-guard: specialized compatibility parser recognizes legacy variants without adding styles.
    legacy_variant? =
      Enum.any?(
        custom_tokens,
        &(&1 in ~w(staff-button-primary staff-button-outline staff-button-danger staff-button-ghost))
      )

    variant_class =
      if assigns[:variant],
        do: Map.fetch!(variants, assigns[:variant]),
        else: if(legacy_variant?, do: nil, else: variants["outline"])

    custom =
      if assigns[:variant] do
        # admin-ui-guard: specialized compatibility parser removes conflicting legacy variants.
        Enum.reject(
          custom_tokens,
          &(&1 in ~w(staff-button-primary staff-button-outline staff-button-danger staff-button-ghost))
        )
      else
        custom
      end

    assigns =
      assigns
      |> assign(:button_class, ["staff-button", variant_class, custom])
      |> assign(:button_label, assigns.label || rest[:"aria-label"])
      |> assign(:button_disabled, assigns.busy || rest[:disabled])
      |> assign(:button_rest, Map.drop(rest, [:disabled, :type, :"aria-label"]))

    if rest[:href] || rest[:navigate] || rest[:patch] do
      ~H"""
      <.link
        data-core-button
        class={@button_class}
        aria-label={@button_label}
        aria-busy={@busy && "true"}
        {@button_rest}
      >
        {render_slot(@inner_block)}
      </.link>
      """
    else
      ~H"""
      <button
        type={@type}
        data-core-button
        class={@button_class}
        aria-label={@button_label}
        aria-busy={@busy && "true"}
        disabled={@button_disabled}
        {@button_rest}
      >
        {render_slot(@inner_block)}
      </button>
      """
    end
  end

  @doc "A URL-backed mode choice with a visible and accessible selected state."
  attr :id, :string, required: true
  attr :patch, :string, required: true
  attr :selected, :boolean, default: false
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def mode_choice(assigns) do
    ~H"""
    <%!-- admin-ui-guard: specialized shared mode choice owns active and inactive styling. --%>
    <.link
      id={@id}
      patch={@patch}
      aria-current={@selected && "page"}
      class={[
        "staff-button staff-button-sm",
        if(@selected, do: "staff-button-primary", else: "staff-button-outline"),
        @class
      ]}
    >{render_slot(@inner_block)}</.link>
    """
  end

  @doc """
  Renders an input with label and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument,
  which is used to retrieve the input name, id, and values.
  Otherwise all attributes may be passed explicitly.

  ## Types

  This function accepts all HTML input types, considering that:

    * You may also set `type="select"` to render a `<select>` tag

    * `type="checkbox"` is used exclusively to render boolean values

    * For live file uploads, see `Phoenix.Component.live_file_input/1`

  See https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  for more information. Unsupported types, such as radio, are best
  written directly in your templates.


  ## Select type

  When using `type="select"`, you must pass the `options` and optionally
  a `value` to mark which option should be preselected.

  For more information on what kind of data can be passed to `options` see
  [`options_for_select`](https://hexdocs.pm/phoenix_html/Phoenix.HTML.Form.html#options_for_select/2).
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :hint, :string, default: nil
  attr :unit, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox color date datetime-local email file month number password
               search select tel text textarea time url week hidden)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []
  attr :checked_value, :string, default: "true"
  attr :unchecked_value, :any, default: "false", doc: "Hidden unchecked value, or nil to omit it"
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :any, default: nil, doc: "the input class to use over defaults"
  attr :error_class, :any, default: nil, doc: "the input error class to use over defaults"
  attr :calendar, :boolean, default: true

  attr :rest, :global,
    include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "hidden"} = assigns) do
    ~H"""
    <input type="hidden" id={@id} name={@name} value={@value} {@rest} />
    """
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <fieldset data-slot="field" data-invalid={@errors != [] && "true"} class="staff-field mb-2 w-full">
      <label data-slot="field-label" class="staff-field-label cursor-pointer justify-start gap-3">
        <input
          :if={!is_nil(@unchecked_value)}
          type="hidden"
          name={@name}
          value={@unchecked_value}
          disabled={@rest[:disabled]}
          form={@rest[:form]}
        />
        <input
          type="checkbox"
          id={@id}
          name={@name}
          value={@checked_value}
          checked={@checked}
          aria-invalid={@errors != [] && "true"}
          aria-describedby={input_described_by(assigns)}
          class={[@class || "staff-checkbox", @errors != [] && "staff-checkbox-error!"]}
          {Map.drop(@rest, [:"aria-describedby"])}
        />
        <span :if={@label} class="staff-label-text font-medium">{@label}</span>
      </label>
      <div :if={@errors != []} data-slot="field-error" id={@id && "#{@id}-errors"}>
        <.error :for={msg <- @errors}>{msg}</.error>
      </div>
      <p :if={@hint} id={@id && "#{@id}-hint"} class="text-sm text-base-content/70">{@hint}</p>
    </fieldset>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <fieldset data-slot="field" data-invalid={@errors != [] && "true"} class="staff-field mb-2 w-full">
      <label :if={@label} for={@id} data-slot="field-label" class="staff-field-label">
        <span class="staff-label-text font-medium">{@label}</span>
      </label>
      <.select_control id={@id} enhance={!@multiple}>
        <select
          id={@id}
          name={@name}
          aria-invalid={@errors != [] && "true"}
          aria-describedby={input_described_by(assigns)}
          class={[
            "staff-select w-full",
            @errors != [] && "staff-select-error border-error!",
            @class,
            @multiple && "h-auto py-2"
          ]}
          multiple={@multiple}
          {Map.drop(@rest, [:"aria-describedby"])}
        >
          <option :if={@prompt} value="" disabled selected={@value in [nil, ""]}>
            {@prompt}
          </option>
          {Phoenix.HTML.Form.options_for_select(@options, @value)}
        </select>
      </.select_control>
      <div :if={@errors != []} data-slot="field-error" id={@id && "#{@id}-errors"}>
        <.error :for={msg <- @errors}>{msg}</.error>
      </div>
      <p :if={@hint} id={@id && "#{@id}-hint"} class="text-sm text-base-content/70">{@hint}</p>
    </fieldset>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <fieldset data-slot="field" data-invalid={@errors != [] && "true"} class="staff-field mb-2 w-full">
      <label :if={@label} for={@id} data-slot="field-label" class="staff-field-label">
        <span class="staff-label-text font-medium">{@label}</span>
      </label>
      <textarea
        id={@id}
        name={@name}
        aria-invalid={@errors != [] && "true"}
        aria-describedby={input_described_by(assigns)}
        class={[
          @class || "staff-textarea w-full",
          @errors != [] && (@error_class || "staff-textarea-error border-error!")
        ]}
        {Map.drop(@rest, [:"aria-describedby"])}
      >{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
      <div :if={@errors != []} data-slot="field-error" id={@id && "#{@id}-errors"}>
        <.error :for={msg <- @errors}>{msg}</.error>
      </div>
      <p :if={@hint} id={@id && "#{@id}-hint"} class="text-sm text-base-content/70">{@hint}</p>
    </fieldset>
    """
  end

  # All other inputs text, datetime-local, url, password, etc. are handled here...
  def input(assigns) do
    ~H"""
    <fieldset data-slot="field" data-invalid={@errors != [] && "true"} class="staff-field mb-2 w-full">
      <label :if={@label} for={@id} data-slot="field-label" class="staff-field-label">
        <span class="staff-label-text font-medium">{@label}</span>
      </label>
      <%= cond do %>
        <% @calendar && @type in ["date", "datetime-local"] -> %>
          <div class="staff-calendar-field">
            {input_control(assigns)}
            <.calendar_control
              id={"calendar-#{@id || @name}"}
              disabled={@rest[:disabled] || @rest[:readonly]}
            />
          </div>
        <% @type == "search" -> %>
          <.search_group>{input_control(assigns)}</.search_group>
        <% true -> %>
          {input_control(assigns)}
      <% end %>
      <span :if={@unit} id={@id && "#{@id}-unit"} class="text-sm text-base-content/70">{@unit}</span>
      <div :if={@errors != []} data-slot="field-error" id={@id && "#{@id}-errors"}>
        <.error :for={msg <- @errors}>{msg}</.error>
      </div>
      <p :if={@hint} id={@id && "#{@id}-hint"} class="text-sm text-base-content/70">{@hint}</p>
    </fieldset>
    """
  end

  defp input_described_by(assigns) do
    [
      assigns[:rest][:"aria-describedby"],
      assigns[:hint] && assigns[:id] && "#{assigns.id}-hint",
      assigns[:type] not in ["checkbox", "select", "textarea", "hidden"] && assigns[:unit] &&
        assigns[:id] && "#{assigns.id}-unit",
      assigns[:errors] != [] && assigns[:id] && "#{assigns.id}-errors"
    ]
    |> Enum.reject(&(&1 in [nil, false, ""]))
    |> Enum.join(" ")
    |> case do
      "" -> nil
      ids -> ids
    end
  end

  defp input_control(assigns) do
    ~H"""
    <input
      type={@type}
      data-calendar-input={@calendar && @type in ["date", "datetime-local"]}
      data-range-date={!@calendar && @type == "date"}
      name={@name}
      id={@id}
      value={Phoenix.HTML.Form.normalize_value(@type, @value)}
      aria-invalid={@errors != [] && "true"}
      aria-describedby={input_described_by(assigns)}
      class={[
        @class || "staff-input w-full",
        @errors != [] && (@error_class || "staff-input-error border-error!")
      ]}
      {Map.drop(@rest, [:"aria-describedby"])}
    />
    """
  end

  attr :id, :string, required: true
  attr :fields, :list, default: []
  attr :disabled, :boolean, default: false

  def calendar_control(assigns) do
    ~H"""
    <div
      id={@id}
      class="staff-calendar-control"
      phx-hook="StaffCalendar"
      phx-mounted={JS.ignore_attributes(["data-enhanced"])}
      data-module="/assets/js/shadcn_staff.js"
      data-fields={Jason.encode!(@fields)}
      data-apply={gettext("Apply")}
    >
      <button
        type="button"
        data-calendar-trigger
        disabled={@disabled}
        class="staff-button staff-icon-button staff-button-ghost staff-button-sm"
        aria-haspopup="dialog"
        aria-expanded="false"
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
        aria-controls={"#{@id}-popup"}
        aria-label={if length(@fields) == 2, do: gettext("Period"), else: gettext("Calendar")}
        title={if length(@fields) == 2, do: gettext("Period"), else: gettext("Calendar")}
      >
        <.icon name="hero-calendar-days" class="size-4" />
      </button>
      <dialog
        id={"#{@id}-popup"}
        class="staff-calendar-popup"
        phx-mounted={JS.ignore_attributes(["open"])}
        aria-labelledby={"#{@id}-title"}
      >
        <div class="flex items-center justify-between border-b border-border px-3 py-1.5">
          <h2 id={"#{@id}-title"} class="text-sm font-semibold">
            {if length(@fields) == 2, do: gettext("Period"), else: gettext("Calendar")}
          </h2>
          <button
            type="button"
            data-calendar-close
            class="staff-button staff-icon-button staff-button-ghost staff-button-sm"
            aria-label={gettext("Close")}
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>
        <div id={"#{@id}-root"} phx-update="ignore" data-calendar-root />
      </dialog>
    </div>
    """
  end

  attr :class, :any, default: nil
  slot :inner_block, required: true

  def search_group(assigns) do
    ~H"""
    <div data-slot="input-group" class={["staff-search-group", @class]}>
      <span data-slot="input-group-addon" aria-hidden="true">
        <.icon name="hero-magnifying-glass" class="size-4" />
      </span>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :class, :any, default: nil

  def skeleton(assigns) do
    ~H"""
    <div
      data-slot="skeleton"
      aria-hidden="true"
      class={["rounded-md bg-base-200 motion-safe:animate-pulse", @class]}
    />
    """
  end

  # Helper used by inputs to generate form errors
  defp error(assigns) do
    ~H"""
    <p class="mt-1.5 flex gap-2 items-center text-sm text-error">
      <.icon name="hero-exclamation-circle" class="size-5" />
      {render_slot(@inner_block)}
    </p>
    """
  end

  @doc """
  Renders a header with title.
  """
  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class={[@actions != [] && "flex items-center justify-between gap-6", "pb-4"]}>
      <div>
        <h1 class="text-lg font-semibold leading-8">
          {render_slot(@inner_block)}
        </h1>
        <p :if={@subtitle != []} class="text-sm text-base-content/70">
          {render_slot(@subtitle)}
        </p>
      </div>
      <div class="flex-none">{render_slot(@actions)}</div>
    </header>
    """
  end

  @doc """
  Renders the staff page title, navigation, and actions in the shared header.
  """
  attr :subtitle, :string, default: nil
  attr :compact, :boolean, default: false
  attr :navigation_label, :string, default: nil
  slot :navigation
  slot :actions
  slot :more_actions

  def page_header(assigns) do
    ~H"""
    <div
      :if={@navigation != [] || @actions != [] || @more_actions != [] || @subtitle}
      id="staff-page-header"
      class={["w-full min-w-0", @compact && "staff-settings-page-header"]}
    >
      <div
        :if={@navigation != []}
        class="staff-page-header-two-rows flex h-full w-full min-w-0 items-center gap-1.5"
      >
        <.header_navigation :if={@navigation != []} label={@navigation_label}>
          {render_slot(@navigation)}
        </.header_navigation>
      </div>
      <div
        :if={@actions != [] || @more_actions != []}
        id="staff-header-actions"
        phx-hook="HeaderScroll"
        class="staff-header-actions staff-header-scroll"
      >
        <.toolbar_dropdown :if={@more_actions != []} id="staff-header-more-actions" icon_only>
          {render_slot(@more_actions)}
        </.toolbar_dropdown>
        <div id="staff-header-actions-scroll" class="staff-header-actions-scroll" data-scroll-viewport>
          <div
            id="staff-page-header-actions"
            class="staff-page-header-actions flex w-max min-w-full items-center gap-2 whitespace-nowrap"
          >
            {render_slot(@actions)}
          </div>
        </div>
      </div>
      <p :if={@subtitle} class={["text-sm text-base-content/70", !@compact && "mt-1"]}>{@subtitle}</p>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(popover)
  slot :inner_block, required: true

  def action_menu_content(assigns) do
    ~H"""
    <div
      id={@id}
      class={@class}
      phx-hook="StaffActionDropdown"
      data-module="/assets/js/staff_menus.js"
      role="menu"
      data-action-menu
      data-slot="dropdown-menu-content"
      {@rest}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc """
  Renders the controls for a staff list page in one compact row.

  The shared staff header owns the page title. Filters and actions are supplied by the page.
  """
  attr :id, :string, required: true
  attr :more_id, :string, default: nil
  attr :compact, :boolean, default: false
  attr :more_icon_only, :boolean, default: false
  slot :filters
  slot :primary_action
  slot :more_actions

  def page_toolbar(assigns) do
    ~H"""
    <div
      :if={@filters != [] || @more_actions != [] || @primary_action != []}
      id={@id}
      class="staff-page-toolbar flex min-w-0 flex-wrap items-center gap-2"
    >
      <div :if={@filters != []} class="staff-page-toolbar-filters min-w-0 flex-1">
        {render_slot(@filters)}
      </div>
      <div
        :if={@more_actions != [] or @primary_action != []}
        class="staff-page-toolbar-actions ml-auto flex shrink-0 items-center gap-2"
      >
        <.toolbar_dropdown
          :if={@more_actions != []}
          id={@more_id || "#{@id}-more-actions"}
          icon_only={@more_icon_only}
        >
          {render_slot(@more_actions)}
        </.toolbar_dropdown>
        {render_slot(@primary_action)}
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :icon_only, :boolean, default: false
  slot :inner_block, required: true

  def toolbar_dropdown(assigns) do
    ~H"""
    <details
      id={@id}
      class="staff-popover-anchor staff-popover-anchor-end staff-toolbar-dropdown"
      data-toolbar-dropdown
    >
      <summary
        data-slot="dropdown-menu-trigger"
        aria-haspopup="menu"
        aria-expanded="false"
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
        aria-controls={"#{@id}-content"}
        class="staff-button staff-button-ghost staff-button-sm cursor-pointer list-none"
      >
        <.icon name="hero-ellipsis-horizontal" class="size-4" />
        <span class={@icon_only && "sr-only"}>{gettext("More")}</span>
      </summary>
      <.action_menu_content
        id={"#{@id}-content"}
        aria-label={gettext("More")}
        class="staff-popover-content staff-toolbar-dropdown-content"
      >
        {render_slot(@inner_block)}
      </.action_menu_content>
    </details>
    """
  end

  attr :label, :string, default: nil
  slot :inner_block, required: true

  def header_navigation(assigns) do
    ~H"""
    <div
      id="staff-page-header-navigation-scroll"
      phx-hook="HeaderScroll"
      class="staff-header-scroll min-w-0 flex-1"
    >
      <nav
        id="staff-page-header-navigation"
        phx-hook="ActiveSectionNav"
        data-scroll-viewport
        class="staff-page-header-navigation min-w-0 flex-1 overflow-x-auto"
        aria-label={@label || gettext("Page sections")}
      >
        {render_slot(@inner_block)}
      </nav>
    </div>
    """
  end

  attr :id, :any, required: true
  attr :enhance, :boolean, default: true
  slot :inner_block, required: true

  def select_control(assigns) do
    ~H"""
    <%= if @id && @enhance do %>
      <span
        id={"#{@id}-control"}
        class="contents"
        phx-hook="StaffSelect"
        data-module="/assets/js/staff_select.js"
      >
        {render_slot(@inner_block)}
        <span id={"#{@id}-picker"} class="contents" phx-update="ignore" data-select-root></span>
      </span>
    <% else %>
      {render_slot(@inner_block)}
    <% end %>
    """
  end

  attr :icon, :string, default: "hero-inbox"
  attr :title, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block

  def empty_state(assigns) do
    ~H"""
    <div
      data-slot="empty"
      class={[
        "flex flex-col items-center justify-center gap-2 py-12 text-center text-base-content/50",
        @class
      ]}
      {@rest}
    >
      <div data-slot="empty-header" class="grid justify-items-center gap-2">
        <span
          data-slot="empty-media"
          class="grid size-9 place-items-center rounded-md bg-base-200 text-base-content/65"
        >
          <.icon name={@icon} class="size-5" />
        </span>
        <p data-slot="empty-title" class="text-sm font-medium text-base-content/75">{@title}</p>
      </div>
      <div :if={@inner_block != []} data-slot="empty-content">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def card(assigns) do
    ~H"""
    <div data-slot="card" class={["rounded-box border border-base-300 bg-base-100", @class]} {@rest}>
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc """
  Renders a table with generic styling.

  ## Examples

      <.table id="users" rows={@users}>
        <:col :let={user} label="id">{user.id}</:col>
        <:col :let={user} label="username">{user.username}</:col>
      </.table>
  """
  attr :meta, Flop.Meta, default: nil, doc: "Flop meta for sorting"
  attr :path_fn, :any, default: nil, doc: "Function that takes a map of params and returns a URL"
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :variant, :atom, default: :legacy
  attr :selected, :any, default: MapSet.new()
  attr :select_event, :any, default: "select"
  attr :target, :any, default: nil
  attr :row_label, :any, default: nil
  attr :sort_path, :any, default: nil
  attr :sort_current, :string, default: nil
  attr :sort_direction, :string, default: nil
  attr :row_id, :any, default: nil, doc: "the function for generating the row id"
  attr :row_click, :any, default: nil, doc: "the function for handling phx-click on each row"
  attr :staff_id, :string, default: nil, doc: "Employee ID for column preferences"
  attr :list_id, :string, default: nil, doc: "Stable list key for column preferences"
  attr :empty_title, :string, default: nil
  attr :sticky_leading, :boolean, default: false
  attr :show_column_chooser, :boolean, default: true

  attr :body_hook, :string, default: nil
  attr :row_attrs, :any, default: nil

  attr :row_item, :any,
    default: &Function.identity/1,
    doc: "the function for mapping each row before calling the :col and :action slots"

  slot :col, required: true do
    attr :label, :string
    attr :sort, :string, doc: "Field name for Flop sorting"
    attr :secondary, :boolean, doc: "Hidden on phones"
    attr :key, :string, doc: "Foundation column preference key"
    attr :numeric, :boolean, doc: "Foundation right alignment"
    attr :field, :atom, doc: "Plain value in the foundation mobile detail row"
  end

  slot :action, doc: "the slot for showing user actions in the last table column"
  slot :select_header, doc: "the optional selection control in the first column heading"

  def table(assigns) do
    assigns =
      with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
        assign(assigns, row_id: assigns.row_id || fn {id, _item} -> id end)
      end

    assigns =
      assign(assigns,
        column_chooser?:
          assigns.show_column_chooser &&
            Enum.count(assigns.col, &choosable_column?/1) >= 2,
        has_primary_column?:
          Enum.any?(assigns.col, fn col -> choosable_column?(col) && !col[:secondary] end),
        first_named_column_key:
          assigns.col
          |> Enum.with_index()
          |> Enum.find_value(fn {col, index} ->
            choosable_column?(col) && column_key(col, index)
          end),
        chooser_instance_key:
          :erlang.phash2(
            {assigns.list_id || assigns.id,
             Enum.map(assigns.col, fn col ->
               {col[:key], col[:sort], col[:label], col[:secondary]}
             end)}
          )
      )

    ~H"""
    <div class="staff-table-area space-y-2">
      <div :if={@column_chooser?} class="staff-table-column-actions">
        <.toolbar_dropdown id={"#{@id}-columns-actions"} icon_only>
          <.table_columns_menu
            id={@id}
            instance_key={@chooser_instance_key}
            columns={@col}
            staff_id={@staff_id}
            list_id={@list_id}
          />
        </.toolbar_dropdown>
      </div>
      <div
        data-slot="table-container"
        class="overflow-x-auto overflow-y-visible sm:border sm:border-base-300 rounded-box"
      >
        <table
          id={"#{@id}-table"}
          data-slot="table"
          class={[
            "staff-table staff-table-zebra staff-table-sm max-sm:block",
            @sticky_leading && "table-leading-actions"
          ]}
          aria-label={gettext("Results")}
        >
          <thead class="max-sm:hidden">
            <tr>
              <th :if={@variant == :foundation} scope="col">
                <span class="sr-only">{gettext("Select")}</span>
              </th>
              <th
                :for={{col, index} <- Enum.with_index(@col)}
                scope="col"
                data-column={column_key(col, index)}
                aria-sort={
                  if col[:sort] && @sort_current == col[:sort],
                    do: if(@sort_direction == "desc", do: "descending", else: "ascending"),
                    else: nil
                }
                class={[
                  col[:numeric] && "text-right",
                  col[:secondary] && "foundation-column-secondary",
                  col[:secondary] && @column_chooser? && !@has_primary_column? &&
                    column_key(col, index) == @first_named_column_key && "foundation-column-visible"
                ]}
              >
                <%= if index == 0 and @select_header != [] do %>
                  {render_slot(@select_header)}
                <% else %>
                  <%= if col[:sort] && @sort_path do %>
                    <.link
                      patch={@sort_path.(col[:sort])}
                      class="inline-flex items-center gap-1 hover:text-primary"
                    >
                      {col[:label]}
                      <span :if={@sort_current == col[:sort]} aria-hidden="true">
                        {if @sort_direction == "desc", do: "↓", else: "↑"}
                      </span>
                    </.link>
                  <% else %>
                    <%= if col[:sort] && @meta && @path_fn do %>
                      <% current_sort? =
                        @meta.flop.order_by |> List.wrap() |> List.first() |> to_string() ==
                          col[:sort] %>
                      <% direction =
                        if current_sort? and
                             @meta.flop.order_directions |> List.wrap() |> List.first() == :asc,
                           do: "desc",
                           else: "asc" %>
                      <.link
                        patch={
                          @path_fn.(%{"order_by" => [col[:sort]], "order_directions" => [direction]})
                        }
                        class="flex items-center gap-1 hover:text-primary transition-colors group select-none"
                      >
                        {col[:label]}
                        <.icon
                          :if={current_sort? && direction == "desc"}
                          name="hero-chevron-up"
                          class="size-4"
                        />
                        <.icon
                          :if={current_sort? && direction == "asc"}
                          name="hero-chevron-down"
                          class="size-4"
                        />
                        <.icon
                          :if={!current_sort?}
                          name="hero-chevron-up-down"
                          class="size-4 opacity-0 group-hover:opacity-50 transition-opacity"
                        />
                      </.link>
                    <% else %>
                      {col[:label]}
                    <% end %>
                  <% end %>
                <% end %>
              </th>
              <th :if={@action != []}>
                <span class="sr-only">{gettext("Actions")}</span>
              </th>
            </tr>
          </thead>
          <tbody
            id={@id}
            phx-hook={@body_hook}
            phx-update={is_struct(@rows, Phoenix.LiveView.LiveStream) && "stream"}
            class="max-sm:block max-sm:space-y-2"
          >
            <tr
              :for={row <- @rows}
              id={@row_id && @row_id.(row)}
              {@row_attrs && @row_attrs.(row) || %{}}
              class="max-sm:block max-sm:rounded-box max-sm:border max-sm:border-base-300 max-sm:bg-base-100! max-sm:px-1 max-sm:py-2"
            >
              <td :if={@variant == :foundation} class="max-sm:block">
                <input
                  type="checkbox"
                  phx-click={@select_event}
                  phx-target={@target}
                  phx-value-id={row.id}
                  checked={MapSet.member?(@selected, row.id)}
                  aria-label={
                    gettext("Select %{name}",
                      name:
                        if(@row_label,
                          do: @row_label.(row),
                          else: Map.get(row, :name, to_string(row.id))
                        )
                    )
                  }
                />
              </td>
              <td
                :for={{col, index} <- Enum.with_index(@col)}
                phx-click={@row_click && @row_click.(row)}
                data-label={col[:label]}
                data-column={column_key(col, index)}
                class={[
                  "max-sm:flex max-sm:items-center max-sm:justify-between max-sm:gap-3 max-sm:py-1.5 max-sm:text-right",
                  "max-sm:before:content-[attr(data-label)] max-sm:before:text-xs max-sm:before:text-base-content/50 max-sm:before:text-left",
                  col[:secondary] && "foundation-column-secondary",
                  col[:secondary] && @column_chooser? && !@has_primary_column? &&
                    column_key(col, index) == @first_named_column_key && "foundation-column-visible",
                  col[:numeric] && "text-right",
                  @row_click && "hover:cursor-pointer"
                ]}
              >
                {render_slot(col, @row_item.(row))}
              </td>
              <td :if={Enum.any?(@col, & &1[:secondary])} class="sm:hidden max-sm:block max-sm:py-1">
                <details class="staff-row-details">
                  <summary class="text-xs font-medium">{gettext("More details")}</summary>
                </details>
              </td>
              <td :if={@action != []} class="w-0 font-semibold max-sm:block max-sm:w-auto max-sm:pt-2">
                <div class="flex gap-4 max-sm:justify-end">
                  <%= for action <- @action do %>
                    {render_slot(action, @row_item.(row))}
                  <% end %>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <.empty_state
        :if={@empty_title && ((@meta && @meta.total_count == 0) || @rows == [])}
        title={@empty_title}
      />
    </div>
    """
  end

  @doc "Renders the shared column disclosure inside a staff toolbar menu."
  attr :id, :string, required: true
  attr :columns, :list, required: true
  attr :staff_id, :string, required: true
  attr :list_id, :string, default: nil
  attr :instance_key, :integer, default: nil
  attr :min_one, :boolean, default: true
  attr :separator, :boolean, default: false

  def table_columns_menu(assigns) do
    ~H"""
    <details class={[
      "staff-columns-disclosure w-full",
      @separator && "border-t border-base-300 pt-1"
    ]}>
      <%!-- admin-ui-guard: specialized native details summary preserves column chooser disclosure semantics. --%>
      <summary class="staff-dropdown-item cursor-pointer">
        <.icon name="hero-adjustments-horizontal" class="size-4" /> {gettext("Visible columns")}
        <.icon name="chevron-right" class="staff-dropdown-disclosure ml-auto size-4" />
      </summary>
      <div id={@instance_key && "#{@id}-columns"}>
        <.table_column_chooser
          id={@id}
          instance_key={@instance_key}
          columns={@columns}
          staff_id={@staff_id}
          list_id={@list_id || @id}
          compact
          min_one={@min_one}
        />
      </div>
    </details>
    """
  end

  attr :id, :string, required: true
  attr :columns, :list, required: true
  attr :staff_id, :string, default: nil
  attr :list_id, :string, default: nil
  attr :compact, :boolean, default: false
  attr :min_one, :boolean, default: false
  attr :instance_key, :integer, default: nil

  def table_column_chooser(assigns) do
    columns =
      assigns.columns
      |> Enum.with_index()
      |> Enum.filter(fn {col, _index} -> choosable_column?(col) end)

    assigns =
      assign(assigns,
        choosable_columns: columns,
        has_primary_column?: Enum.any?(columns, fn {col, _index} -> !col[:secondary] end),
        first_named_key:
          case columns do
            [{col, index} | _] -> column_key(col, index)
            [] -> nil
          end
      )

    ~H"""
    <fieldset
      id={if(@instance_key, do: "#{@id}-columns-#{@instance_key}", else: "#{@id}-columns")}
      phx-hook="FoundationColumns"
      phx-update="ignore"
      data-staff-id={@staff_id}
      data-list-id={@list_id || @id}
      data-table-id={"#{@id}-table"}
      data-min-one={@min_one && "true"}
      class={if(@compact, do: "grid grid-cols-1 gap-0.5 p-1", else: "flex flex-wrap gap-3 p-2")}
    >
      <legend class={
        if(@compact, do: "sr-only", else: "px-1 text-xs font-semibold text-base-content/60")
      }>
        {gettext("Visible columns")}
      </legend>
      <label
        :for={{col, index} <- @choosable_columns}
        :if={!@compact}
        class="flex items-center gap-2 whitespace-nowrap"
      >
        <input
          type="checkbox"
          data-column={column_key(col, index)}
          checked={!col[:secondary]}
          disabled={!col[:secondary]}
        />{col[:label]}
      </label>
      <label
        :for={{col, index} <- @choosable_columns}
        :if={@compact}
        class="staff-checkbox-row whitespace-nowrap"
      >
        <input
          type="checkbox"
          class="staff-checkbox staff-checkbox-sm"
          data-column={column_key(col, index)}
          checked={
            !col[:secondary] ||
              (@min_one && !@has_primary_column? &&
                 column_key(col, index) == @first_named_key)
          }
        />{col[:label]}
      </label>
      <p :if={@compact && @min_one} class="px-2 pt-1 text-xs text-base-content/60">
        {gettext("Keep at least one column visible")}
      </p>
    </fieldset>
    """
  end

  defp column_key(col, index), do: col[:key] || col[:sort] || "column-#{index}"

  defp choosable_column?(col), do: col[:label] not in [nil, ""] && col[:key] != "actions"

  @doc """
  Renders a data list.

  ## Examples

      <.list>
        <:item title="Title">{@post.title}</:item>
        <:item title="Views">{@post.views}</:item>
      </.list>
  """
  slot :item, required: true do
    attr :title, :string, required: true
  end

  def list(assigns) do
    ~H"""
    <ul class="staff-list">
      <li :for={item <- @item} class="staff-list-row">
        <div class="staff-list-col-grow">
          <div class="font-bold">{item.title}</div>
          <div>{render_slot(item)}</div>
        </div>
      </li>
    </ul>
    """
  end

  @doc """
  Renders a slide-over (drawer) for forms.
  """
  attr :id, :string, required: true
  attr :show, :boolean, default: false
  attr :title, :string, required: true
  attr :on_close, JS, required: true
  attr :return_focus_id, :string, default: nil
  attr :wide, :boolean, default: false
  attr :mobile_drawer, :boolean, default: false
  slot :inner_block, required: true

  def slide_over(assigns) do
    ~H"""
    <dialog
      id={"#{@id}-dialog"}
      class="staff-dialog staff-sheet-dialog"
      aria-labelledby={"#{@id}-sheet-title"}
      phx-mounted={JS.ignore_attributes("open")}
    >
      <div class="staff-sheet-side" data-mobile-drawer={@mobile_drawer}>
        <button
          type="button"
          tabindex="-1"
          class="staff-sheet-overlay"
          data-slot="sheet-overlay"
          aria-label={gettext("Close")}
          phx-click={@on_close}
          data-sheet-overlay
        ></button>
        <div
          id={"#{@id}-sheet"}
          data-slot="sheet-content"
          data-open={to_string(@show)}
          data-return-focus-id={@return_focus_id}
          phx-hook="StaffSheet"
          class={[
            "bg-base-100 text-base-content h-dvh w-full p-0 flex flex-col border-l border-base-300",
            if(@wide, do: "max-w-2xl", else: "max-w-md")
          ]}
        >
          <div
            :if={@mobile_drawer}
            data-slot="drawer-handle"
            class="staff-drawer-handle"
            aria-hidden="true"
          />
          <div
            data-slot="sheet-header"
            class="p-4 sm:p-6 border-b border-base-300 flex items-center justify-between shrink-0 gap-3"
          >
            <h2 id={"#{@id}-sheet-title"} data-slot="sheet-title" class="text-lg font-semibold">
              {@title}
            </h2>
            <button
              type="button"
              class="staff-button staff-button-ghost staff-icon-button staff-button-sm"
              phx-click={@on_close}
              autofocus
              data-sheet-close
              data-slot="sheet-close"
              aria-label={gettext("Close")}
            >
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>
          <div class="flex-1 overflow-y-auto overscroll-contain p-4 sm:p-6">
            {render_slot(@inner_block)}
          </div>
        </div>
      </div>
    </dialog>
    """
  end

  @doc """
  Renders a dialog controlled by LiveView state.
  """
  attr :id, :string, required: true
  attr :show, :boolean, default: false
  attr :title, :string, default: nil
  attr :description, :string, default: nil
  attr :on_cancel, JS, default: %JS{}
  attr :on_confirm, JS, default: nil
  attr :confirm_label, :string, default: "Confirm"
  attr :danger, :boolean, default: false
  slot :inner_block

  def modal(%{on_confirm: %JS{}, inner_block: [], title: title, description: message} = assigns)
      when is_binary(title) and is_binary(message) do
    ~H"""
    <DelivestWeb.Staff.Confirmation.dialog
      :if={@show}
      id={@id}
      title={@title}
      message={@description}
      action={@confirm_label}
      cancel={gettext("Cancel")}
      danger={@danger}
      stay_event={@on_cancel}
      action_event={@on_confirm}
      backdrop_dismiss
    />
    """
  end

  def modal(assigns) do
    ~H"""
    <dialog
      id={@id}
      class={["staff-dialog", @show && "staff-dialog-open"]}
      role="dialog"
      aria-modal="true"
      aria-labelledby={@title && "#{@id}-title"}
      aria-describedby={@description && "#{@id}-description"}
      data-open={to_string(@show)}
      phx-hook="FoundationDialog"
      phx-mounted={JS.ignore_attributes("open")}
    >
      <div data-slot="dialog-content" class="staff-dialog-content border border-base-300">
        <h3 :if={@title} id={"#{@id}-title"} class="font-bold text-lg">{@title}</h3>
        <p :if={@description} id={"#{@id}-description"} class="py-4 text-base-content/70">
          {@description}
        </p>

        {render_slot(@inner_block)}

        <div :if={@on_confirm} class="staff-dialog-footer">
          <button
            type="button"
            autofocus
            class="staff-button staff-button-outline staff-button-sm"
            phx-click={@on_cancel}
          >
            {gettext("Cancel")}
          </button>

          <button
            type="button"
            class={[
              "staff-button staff-button-sm",
              @danger && "staff-button-danger",
              !@danger && "staff-button-primary"
            ]}
            phx-click={@on_confirm}
          >
            {@confirm_label}
          </button>
        </div>
      </div>

      <button
        type="button"
        tabindex="-1"
        class="staff-dialog-overlay"
        data-dialog-dismiss
        phx-click={@on_cancel}
        aria-label={gettext("Close")}
      />
    </dialog>
    """
  end

  @doc """
  Renders pagination and page size selector using Flop.Meta.
  """
  attr :meta, Flop.Meta, required: true
  attr :id, :string, default: "page-size-form"
  attr :page_sizes, :list, default: [20, 50, 100]
  attr :has_next, :boolean, default: false

  attr :path_fn, :any,
    required: true,
    doc: "Function that takes a map of params and returns a URL"

  def pagination(assigns) do
    page_sizes =
      if is_integer(assigns.meta.page_size) and assigns.meta.page_size > 0 do
        [assigns.meta.page_size | assigns.page_sizes] |> Enum.uniq() |> Enum.sort()
      else
        assigns.page_sizes
      end

    assigns = assign(assigns, :page_sizes, page_sizes)

    ~H"""
    <div
      :if={
        DelivestWeb.Staff.PaginationPolicy.show?(
          @meta.total_count,
          @meta.page_size,
          @meta.current_page,
          @has_next
        )
      }
      data-slot="pagination"
      class="flex flex-col sm:flex-row items-center justify-between w-full gap-4 mt-4"
    >
      <div class="flex items-center gap-2">
        <span class="text-sm text-base-content/60">{gettext("Show")}</span>
        <form id={@id} phx-change="update_page_size">
          <.select_control id={"#{@id}-size"}>
            <select
              id={"#{@id}-size"}
              name="page_size"
              class="staff-select staff-select-sm"
              aria-label={gettext("Page size")}
            >
              <%= for size <- @page_sizes do %>
                <option value={size} selected={@meta.page_size == size}>{size}</option>
              <% end %>
            </select>
          </.select_control>
        </form>
      </div>

      <.pagination_navigation
        current={@meta.current_page}
        total={@meta.total_pages}
        has_next={@has_next}
        path_fn={@path_fn}
      />
    </div>
    """
  end

  attr :current, :integer, required: true
  attr :total, :integer, default: nil
  attr :has_next, :boolean, default: false
  attr :path_fn, :any, default: nil
  attr :event, :string, default: nil
  attr :label, :string, default: nil

  def pagination_navigation(assigns) do
    assigns = update(assigns, :label, &(&1 || gettext("Pagination")))

    ~H"""
    <nav :if={is_nil(@total) or @total > 1} aria-label={@label} data-slot="pagination-nav">
      <ul data-slot="pagination-content" class="flex items-center gap-1">
        <li data-slot="pagination-item">
          <.pagination_link
            :if={@current > 1}
            path={@path_fn && @path_fn.(%{"page" => @current - 1})}
            event={@event}
            page={@current - 1}
            label={gettext("Previous")}
            rel="prev"
          >
            <.icon name="hero-chevron-right" class="size-4 rotate-180" />
          </.pagination_link>
        </li>
        <li
          :for={page <- if(is_integer(@total), do: pagination_pages(@current, @total), else: [])}
          data-slot="pagination-item"
        >
          <span :if={page == :gap} class="grid size-8 place-items-center" aria-hidden="true">…</span>
          <span
            :if={page == @current}
            aria-current="page"
            aria-label={gettext("Page %{current} of %{total}", current: page, total: @total)}
            class="staff-button staff-button-sm staff-button-outline min-w-8"
          >{page}</span>
          <.pagination_link
            :if={is_integer(page) && page != @current}
            path={@path_fn && @path_fn.(%{"page" => page})}
            event={@event}
            page={page}
            label={gettext("Page %{current} of %{total}", current: page, total: @total)}
          >{page}</.pagination_link>
        </li>
        <li data-slot="pagination-item">
          <.pagination_link
            :if={if(is_nil(@total), do: @has_next, else: @current < @total)}
            path={@path_fn && @path_fn.(%{"page" => @current + 1})}
            event={@event}
            page={@current + 1}
            label={gettext("Next")}
            rel="next"
          >
            <.icon name="hero-chevron-right" class="size-4" />
          </.pagination_link>
        </li>
      </ul>
    </nav>
    """
  end

  attr :id, :string, default: nil
  attr :path, :string, default: nil
  attr :event, :string, default: nil
  attr :page, :integer, default: nil
  attr :rel, :string, default: nil
  attr :label, :string, required: true
  slot :inner_block, required: true

  def pagination_link(assigns) do
    ~H"""
    <%= if @path do %>
      <.link
        id={@id}
        patch={@path}
        rel={@rel}
        data-slot="pagination-link"
        aria-label={@label}
        class="staff-button staff-button-ghost staff-button-sm min-w-8"
      >{render_slot(@inner_block)}</.link>
    <% else %>
      <button
        id={@id}
        type="button"
        phx-click={@event}
        phx-value-page={@page}
        data-slot="pagination-link"
        aria-label={@label}
        class="staff-button staff-button-ghost staff-button-sm min-w-8"
      >{render_slot(@inner_block)}</button>
    <% end %>
    """
  end

  defp pagination_pages(current, total) do
    [1, current, total]
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.chunk_every(2, 1)
    |> Enum.flat_map(fn
      [page, next] when next - page == 2 -> [page, page + 1]
      [page, next] when next - page > 2 -> [page, :gap]
      [page | _] -> [page]
    end)
  end

  @doc """
  Renders a Lucide icon as an inline, server-rendered SVG.

  Size and color follow the supplied utility classes. Existing `hero-*` names
  remain compatibility inputs and resolve to explicit Lucide equivalents.
  The pinned geometry and license live in `priv/lucide`; no browser JS is needed.

  ## Examples

      <.icon name="x" />
      <.icon name="refresh-cw" class="ml-1 size-3 motion-safe:animate-spin" />
  """
  attr :name, :string, required: true
  attr :class, :any, default: "size-4"
  attr :rest, :global

  def icon(assigns) do
    name = DelivestWeb.LucideIcons.resolve!(assigns.name)
    assigns = assign(assigns, icon_name: name, svg_body: DelivestWeb.LucideIcons.body!(name))

    ~H"""
    <svg
      xmlns="http://www.w3.org/2000/svg"
      width="24"
      height="24"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="2"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
      focusable="false"
      data-lucide={@icon_name}
      class={["lucide inline-block shrink-0", "lucide-#{@icon_name}", @class]}
      {@rest}
    >
      {Phoenix.HTML.raw(@svg_body)}
    </svg>
    """
  end

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 300,
      transition:
        {"transition-all ease-out duration-300",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95",
         "opacity-100 translate-y-0 sm:scale-100"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 200,
      transition:
        {"transition-all ease-in duration-200", "opacity-100 translate-y-0 sm:scale-100",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95"}
    )
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    # When using gettext, we typically pass the strings we want
    # to translate as a static argument:
    #
    #     # Translate the number of files with plural rules
    #     dngettext("errors", "1 file", "%{count} files", count)
    #
    # However the error messages in our forms and APIs are generated
    # dynamically, so we need to translate them by calling Gettext
    # with our gettext backend as first argument. Translations are
    # available in the errors.po file (as we use the "errors" domain).
    if count = opts[:count] do
      Gettext.dngettext(DelivestWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(DelivestWeb.Gettext, "errors", msg, opts)
    end
  end

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end
end
