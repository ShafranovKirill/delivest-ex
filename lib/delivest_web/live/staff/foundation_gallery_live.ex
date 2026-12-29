defmodule DelivestWeb.Staff.FoundationGalleryLive do
  @moduledoc """
  Development and test only foundation gallery. Fixtures never touch production data.

  Recommended entry points are FoundationComponents.data_table for lists,
  FoundationComponents.form_section and form_actions for editors, FoundationComponents.confirm_dialog for
  confirmations, and FoundationComponents.side_panel for contextual editing.
  The gallery exercises these facades with native forms and LiveView events.
  """
  use DelivestWeb, :live_view
  import DelivestWeb.Staff.FoundationComponents
  alias DelivestWeb.Staff.Foundation.{FormState, ListState}

  @base_products [
    %{
      id: "p1",
      name: "Classic pizza with a deliberately long product name",
      price: "890 ₽",
      status: "Active"
    },
    %{id: "p2", name: "Mushroom soup", price: "390 ₽", status: "Paused"},
    %{id: "p3", name: "Orange juice", price: "250 ₽", status: "Active"}
  ]
  @products @base_products ++
              Enum.map(4..32, fn id ->
                %{
                  id: "p#{id}",
                  name: "Fixture product #{id}",
                  price: "#{id * 10} ₽",
                  status: if(rem(id, 2) == 0, do: "Active", else: "Paused")
                }
              end)
  @columns [
    %{
      key: "name",
      field: :name,
      label: "Name",
      sortable: true,
      numeric: false,
      secondary: false,
      link: true,
      required: true
    },
    %{
      key: "price",
      field: :price,
      label: "Price",
      sortable: false,
      numeric: true,
      secondary: false
    },
    %{
      key: "status",
      field: :status,
      label: "Status",
      sortable: false,
      numeric: false,
      secondary: true
    }
  ]
  @saved %{"name" => "Demo branch", "code" => "DEMO", "slug" => "demo"}
  @latest %{"name" => "Latest branch", "code" => "DEMO", "slug" => "demo"}
  @compact_baseline %{
    "fulfillment" => %{
      "preorder_enabled" => "true",
      "preorder_when_closed" => "false",
      "preorder_days" => "2"
    },
    "kitchen" => %{"enabled" => "true", "lead_minutes" => "15"}
  }
  @frontpad_baseline %{
    "frontpad" => %{
      "api_key" => "",
      "affiliate" => "42",
      "price_override" => "false",
      "sync_stops" => "true",
      "status_reconciliation" => "false",
      "delivery_article" => "",
      "statuses" => %{"accepted" => "10", "ready" => "20"},
      "payments" => %{"cash" => "1", "card_offline" => "2"},
      "tags" => %{"app" => "7", "paid_online" => "8"}
    }
  }

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Foundation gallery",
       foundation_workspace: true,
       gallery_view: "list",
       selected_id: nil,
       form_state: FormState.new(@saved),
       compact_draft: @compact_baseline,
       compact_saved: nil,
       compact_error: nil,
       frontpad_draft: @frontpad_baseline,
       frontpad_saved: nil,
       frontpad_error: nil,
       panel: false,
       panel_draft: "Fixture note",
       panel_saved: "Fixture note",
       panel_confirm: false,
       density: "normal",
       picker_open: false,
       picker_ids: [],
       scope_query: "",
       feature_desired: true,
       pending_nav: nil,
       allow_leave: false,
       bulk_pending: false,
       bulk_result: nil,
       shadcn_selection: nil,
       component_saves: 0,
       demo_tabs_mode: 3,
       demo_tabs_saves: 0,
       demo_tabs_draft: %{"required" => "", "second" => ""},
       demo_tabs_error: nil,
       columns: @columns,
       integrations: integration_fixtures()
     )
     |> assign_form()
     |> assign_baseline_forms()}
  end

  @impl true
  def handle_params(params, url, socket) do
    view = if params["view"] in ~w(queue list entity settings), do: params["view"], else: "list"

    parsed_url = URI.parse(url)
    target_url = parsed_url.path <> if(parsed_url.query, do: "?" <> parsed_url.query, else: "")

    if socket.assigns[:gallery_view] == "settings" and view != "settings" and
         not socket.assigns[:allow_leave] and
         FormState.dirty?(socket.assigns.form_state) do
      {:noreply,
       socket
       |> assign(
         form_state: FormState.request_leave(socket.assigns.form_state),
         pending_nav: %{to: target_url, kind: "patch"}
       )
       |> push_patch(to: socket.assigns.current_url)}
    else
      apply_gallery_params(params, view, target_url, socket)
    end
  end

  defp apply_gallery_params(params, view, target_url, socket) do
    scope = if params["scope"] in ["network", "branch-a"], do: params["scope"], else: "network"

    list =
      ListState.from_params(params,
        sorts: ["name", "price"],
        filters: ["status"],
        scope: scope
      )

    {products, total} = fetch_fixture_page(list)

    return_path =
      if is_binary(params["return"]) and
           String.starts_with?(params["return"], "/staff/foundation-gallery?"),
         do: params["return"],
         else: gallery_path("list", list)

    selected_product = Enum.find(@products, &(&1.id == params["id"]))

    products =
      Enum.map(products, fn product ->
        Map.put(product, :path, entity_path(product.id, gallery_path("list", list)))
      end)

    {:noreply,
     assign(socket,
       gallery_view: view,
       list: list,
       products: products,
       total: total,
       selected_product: selected_product,
       return_path: return_path,
       selected_id: params["id"],
       current_url: target_url,
       pending_nav:
         if(socket.assigns.form_state.confirmation == :leave,
           do: socket.assigns.pending_nav,
           else: nil
         ),
       allow_leave: false,
       bulk_pending: false
     )}
  end

  @impl true
  def handle_event("demo_tabs_change", params, socket) do
    {:noreply,
     assign(socket,
       demo_tabs_draft:
         Map.merge(socket.assigns.demo_tabs_draft, Map.take(params, ["required", "second"]))
     )}
  end

  def handle_event("demo_tabs_save", params, socket) do
    draft = Map.merge(socket.assigns.demo_tabs_draft, Map.take(params, ["required", "second"]))

    cond do
      String.trim(draft["required"]) == "" ->
        {:noreply,
         assign(socket, demo_tabs_draft: draft, demo_tabs_error: gettext("Required value"))}

      socket.assigns.demo_tabs_mode == 4 ->
        {:noreply,
         assign(socket, demo_tabs_draft: draft, demo_tabs_error: gettext("Second value"))}

      true ->
        {:noreply,
         socket
         |> assign(demo_tabs_draft: draft, demo_tabs_error: nil)
         |> update(:demo_tabs_saves, &(&1 + 1))}
    end
  end

  def handle_event("demo_tabs_mode", %{"mode" => mode}, socket) do
    {:noreply, assign(socket, demo_tabs_mode: String.to_integer(mode))}
  end

  @impl true
  def handle_event("shadcn_combobox_select", %{"value" => value}, socket)
      when value in ["Classic pizza", "Mushroom soup", "Orange juice"] do
    {:noreply, assign(socket, :shadcn_selection, value)}
  end

  def handle_event("shadcn_combobox_select", %{"value" => nil}, socket) do
    {:noreply, assign(socket, :shadcn_selection, nil)}
  end

  def handle_event("shadcn_combobox_select", _params, socket), do: {:noreply, socket}

  def handle_event("component_demo_save", _params, socket),
    do: {:noreply, update(socket, :component_saves, &(&1 + 1))}

  def handle_event("filter", %{"q" => q}, socket) do
    list = ListState.change(socket.assigns.list, %{query: q})
    {:noreply, push_patch(socket, to: gallery_path(socket.assigns.gallery_view, list))}
  end

  def handle_event("select", %{"id" => id}, socket) do
    current = socket.assigns.list.selected

    ids =
      if MapSet.member?(current, id),
        do: MapSet.delete(current, id),
        else: MapSet.put(current, id)

    list = ListState.select(socket.assigns.list, ids, Enum.map(socket.assigns.products, & &1.id))
    {:noreply, assign(socket, list: list)}
  end

  def handle_event("validate", %{"branch" => params}, socket) do
    state = FormState.edit(socket.assigns.form_state, params)
    {:noreply, socket |> assign(form_state: state) |> assign_form()}
  end

  def handle_event("save", %{"branch" => params}, socket) do
    state = FormState.edit(socket.assigns.form_state, params)

    case FormState.begin_save(state) do
      {:error, state} ->
        {:noreply, assign(socket, form_state: state)}

      {:ok, pending} ->
        case validate_branch(params) do
          :ok ->
            {:noreply,
             socket |> assign(form_state: FormState.saved(pending, params)) |> assign_form()}

          errors ->
            {:noreply,
             socket |> assign(form_state: FormState.failed(pending, errors)) |> assign_form()}
        end
    end
  end

  def handle_event("baseline_compact_validate", %{"branch_form" => params}, socket) do
    draft = merge_baseline(socket.assigns.compact_draft, params)

    {:noreply,
     socket
     |> assign(compact_draft: draft, compact_error: compact_error(draft))
     |> assign_baseline_forms()}
  end

  def handle_event("baseline_compact_save", %{"branch_form" => params}, socket) do
    draft = merge_baseline(socket.assigns.compact_draft, params)
    error = compact_error(draft)

    saved =
      if is_nil(error) do
        fulfillment = draft["fulfillment"]

        fulfillment =
          if fulfillment["preorder_enabled"] == "false",
            do: Map.take(fulfillment, ["preorder_enabled"]),
            else: fulfillment

        %{"fulfillment" => fulfillment, "kitchen" => draft["kitchen"]}
      end

    {:noreply,
     socket
     |> assign(
       compact_draft: draft,
       compact_error: error,
       compact_saved: saved || socket.assigns.compact_saved
     )
     |> assign_baseline_forms()}
  end

  def handle_event("baseline_frontpad_validate", %{"crm" => params}, socket) do
    draft = merge_baseline(socket.assigns.frontpad_draft, params)

    {:noreply,
     socket
     |> assign(frontpad_draft: draft, frontpad_error: frontpad_error(draft))
     |> assign_baseline_forms()}
  end

  def handle_event("baseline_frontpad_save", %{"crm" => params}, socket) do
    draft = merge_baseline(socket.assigns.frontpad_draft, params)
    error = frontpad_error(draft)

    {:noreply,
     socket
     |> assign(
       frontpad_draft: draft,
       frontpad_error: error,
       frontpad_saved: if(is_nil(error), do: draft, else: socket.assigns.frontpad_saved)
     )
     |> assign_baseline_forms()}
  end

  def handle_event("cancel", _params, socket),
    do:
      {:noreply, assign(socket, form_state: FormState.request_cancel(socket.assigns.form_state))}

  def handle_event("stay", _params, socket),
    do:
      {:noreply,
       assign(socket, form_state: FormState.stay(socket.assigns.form_state), pending_nav: nil)}

  def handle_event("request_leave", %{"to" => to} = params, socket) do
    if (to == "/staff" or String.starts_with?(to, "/staff/")) and
         FormState.dirty?(socket.assigns.form_state) do
      {:noreply,
       assign(socket,
         form_state: FormState.request_leave(socket.assigns.form_state),
         pending_nav: %{to: to, kind: params["kind"] || "redirect"}
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("confirm_leave", _params, socket) do
    if socket.assigns.form_state.confirmation == :leave and socket.assigns.pending_nav do
      %{to: to, kind: kind} = socket.assigns.pending_nav

      socket =
        socket
        |> assign(
          form_state: FormState.discard(socket.assigns.form_state),
          pending_nav: nil,
          allow_leave: true
        )
        |> assign_form()

      case kind do
        "patch" -> {:noreply, push_patch(socket, to: to)}
        "ordinary" -> {:noreply, redirect(socket, to: to)}
        _ -> {:noreply, push_navigate(socket, to: to)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("discard", _params, socket) do
    {:noreply,
     socket |> assign(form_state: FormState.discard(socket.assigns.form_state)) |> assign_form()}
  end

  def handle_event("open_panel", _params, socket), do: {:noreply, assign(socket, panel: true)}

  def handle_event("panel_change", %{"note" => note}, socket),
    do: {:noreply, assign(socket, panel_draft: note)}

  def handle_event("panel_save", _params, socket),
    do: {:noreply, assign(socket, panel_saved: socket.assigns.panel_draft)}

  def handle_event("stay_panel", _params, socket),
    do: {:noreply, assign(socket, panel_confirm: false)}

  def handle_event("discard_panel", _params, socket),
    do:
      {:noreply,
       assign(socket, panel: false, panel_confirm: false, panel_draft: socket.assigns.panel_saved)}

  def handle_event("density", %{"value" => value}, socket) when value in ~w(normal compact),
    do: {:noreply, assign(socket, density: value)}

  def handle_event("scope_search", %{"q" => query}, socket) when is_binary(query),
    do: {:noreply, assign(socket, scope_query: String.slice(query, 0, 80))}

  def handle_event("scope_search", _params, socket), do: {:noreply, socket}

  def handle_event("toggle_feature", _params, socket),
    do: {:noreply, assign(socket, feature_desired: not socket.assigns.feature_desired)}

  def handle_event("check_connection", %{"id" => id}, socket) do
    integrations =
      Enum.map(socket.assigns.integrations, fn integration ->
        if integration.id == id,
          do: %{
            integration
            | connection_status: :checking,
              connection_summary: "Fixture check in progress"
          },
          else: integration
      end)

    {:noreply, assign(socket, integrations: integrations)}
  end

  def handle_event("finish_connection_check", %{"id" => id}, socket) do
    integrations =
      Enum.map(socket.assigns.integrations, fn integration ->
        if integration.id == id and integration.connection_status == :checking,
          do: %{
            integration
            | connection_status: integration.connection_result,
              connection_summary: "Fixture result; no provider call"
          },
          else: integration
      end)

    {:noreply, assign(socket, integrations: integrations)}
  end

  def handle_event("open_picker", _params, socket),
    do: {:noreply, assign(socket, picker_open: true, panel: false)}

  def handle_event("close_panel", _params, socket) do
    if socket.assigns.panel_draft == socket.assigns.panel_saved,
      do: {:noreply, assign(socket, panel: false)},
      else: {:noreply, assign(socket, panel_confirm: true)}
  end

  def handle_event("request_close", _params, socket) do
    if socket.assigns.panel and socket.assigns.panel_draft != socket.assigns.panel_saved,
      do: {:noreply, assign(socket, panel_confirm: true)},
      else:
        {:noreply,
         assign(socket, form_state: FormState.request_cancel(socket.assigns.form_state))}
  end

  def handle_event("simulate_conflict", _params, socket),
    do: {:noreply, assign(socket, form_state: FormState.conflict(socket.assigns.form_state))}

  def handle_event("conflict_retry", _params, socket),
    do:
      {:noreply,
       socket
       |> assign(
         form_state: FormState.resolve_conflict(socket.assigns.form_state, @latest, :retry)
       )
       |> assign_form()}

  def handle_event("conflict_reload", _params, socket),
    do:
      {:noreply, assign(socket, form_state: FormState.request_reload(socket.assigns.form_state))}

  def handle_event("confirm_reload", _params, socket),
    do:
      {:noreply,
       socket
       |> assign(form_state: FormState.reload_latest(socket.assigns.form_state, @latest))
       |> assign_form()}

  def handle_event("simulate_read_only", _params, socket),
    do: {:noreply, assign(socket, form_state: FormState.read_only(socket.assigns.form_state))}

  def handle_event("simulate_server_error", _params, socket),
    do:
      {:noreply,
       socket
       |> assign(
         form_state:
           FormState.failed(socket.assigns.form_state, %{
             "gallery-branch-form" => "Server unavailable. Retry."
           })
       )
       |> assign_form()}

  def handle_event("request_bulk", _params, socket) do
    if ListState.selected_count(socket.assigns.list) > 0,
      do: {:noreply, assign(socket, bulk_pending: true)},
      else: {:noreply, socket}
  end

  def handle_event("clear_bulk_selection", _params, socket) do
    {:noreply, assign(socket, list: %{socket.assigns.list | selected: MapSet.new()})}
  end

  def handle_event("cancel_bulk", _params, socket),
    do: {:noreply, assign(socket, bulk_pending: false)}

  def handle_event("confirm_bulk", _params, socket) do
    if socket.assigns.bulk_pending do
      result = Enum.map(socket.assigns.list.selected, &{&1, :accepted})

      {:noreply,
       assign(socket,
         bulk_pending: false,
         bulk_result: result,
         list: %{socket.assigns.list | selected: MapSet.new()}
       )}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:picker_saved, ids}, socket),
    do: {:noreply, assign(socket, picker_open: false, picker_ids: ids)}

  def handle_info(:picker_cancelled, socket), do: {:noreply, assign(socket, picker_open: false)}

  defp assign_form(socket) do
    draft = socket.assigns.form_state.draft

    changeset = Delivest.Identity.Branch.changeset(%Delivest.Identity.Branch{}, draft)

    changeset =
      if socket.assigns.form_state.status == :error,
        do: %{changeset | action: :insert},
        else: changeset

    assign(socket, form: to_form(changeset, as: :branch))
  end

  defp assign_baseline_forms(socket) do
    assign(socket,
      compact_form: to_form(socket.assigns.compact_draft, as: :branch_form),
      frontpad_form: to_form(socket.assigns.frontpad_draft, as: :crm)
    )
  end

  defp merge_baseline(draft, params) do
    Map.merge(draft, params, fn _key, old, new ->
      if is_map(old) and is_map(new), do: merge_baseline(old, new), else: new
    end)
  end

  defp compact_error(%{"fulfillment" => fulfillment, "kitchen" => kitchen}) do
    days_valid? =
      if fulfillment["preorder_enabled"] == "false" do
        true
      else
        case Integer.parse(fulfillment["preorder_days"] || "") do
          {days, ""} -> days in 0..30
          _ -> false
        end
      end

    with true <- days_valid?,
         {minutes, ""} <- Integer.parse(kitchen["lead_minutes"] || ""),
         true <- minutes in 0..1440 do
      nil
    else
      _ -> "Enter 0–30 preorder days and 0–1440 kitchen minutes."
    end
  end

  defp frontpad_error(%{"frontpad" => frontpad}) do
    article = frontpad["delivery_article"] || ""

    if article != "" and not String.match?(article, ~r/^\d+$/),
      do: "Delivery article must contain digits only.",
      else: nil
  end

  defp validate_branch(params) do
    changeset = Delivest.Identity.Branch.changeset(%Delivest.Identity.Branch{}, params)

    if changeset.valid? do
      :ok
    else
      Map.new(changeset.errors, fn {field, error} ->
        {"branch-#{field}",
         "#{field_label(field)}: #{DelivestWeb.CoreComponents.translate_error(error)}"}
      end)
    end
  end

  defp field_label(:name), do: gettext("Name")
  defp field_label(:code), do: gettext("Code")
  defp field_label(:slug), do: gettext("Slug")
  defp field_label(field), do: Phoenix.Naming.humanize(field)

  defp fetch_fixture_page(list) do
    filtered =
      Enum.filter(@products, fn product ->
        in_scope = list.scope == "network" or product.id in Enum.map(1..16, &"p#{&1}")

        (list.query == "" or
           String.contains?(String.downcase(product.name), String.downcase(list.query))) and
          list.filters["status"] in [nil, product.status] and in_scope
      end)

    sorted =
      Enum.sort_by(
        filtered,
        fn product -> Map.get(product, String.to_existing_atom(list.sort)) end,
        if(list.direction == "desc", do: :desc, else: :asc)
      )

    {Enum.slice(sorted, (list.page - 1) * list.per_page, list.per_page), length(sorted)}
  end

  defp entity_path(id, return_path),
    do:
      "/staff/foundation-gallery?" <>
        URI.encode_query(%{"view" => "entity", "id" => id, "return" => return_path})

  defp gallery_path(view, list) do
    "/staff/foundation-gallery?" <>
      URI.encode_query(Map.put(ListState.params(list), "view", view))
  end

  defp scope_options(list, view, query) do
    [%{id: "network", label: "Network"}, %{id: "branch-a", label: "Demo branch"}]
    |> Enum.filter(&String.contains?(String.downcase(&1.label), String.downcase(query)))
    |> Enum.map(fn option ->
      Map.put(option, :path, gallery_path(view, ListState.change(list, %{scope: option.id})))
    end)
  end

  defp integration_fixtures do
    [
      %{
        id: "unconfigured",
        title: "Delivery gateway",
        configured: false,
        desired: false,
        effective: false,
        connection_status: :unknown,
        connection_result: :error,
        connection_summary: "No credentials; connection has not been checked",
        capabilities: [%{label: "Orders", state: "Unavailable"}],
        dependencies: [],
        issues: ["Credentials missing"],
        obligations: []
      },
      %{
        id: "configured",
        title: "Payment provider",
        configured: true,
        desired: false,
        effective: false,
        connection_status: :ok,
        connection_result: :ok,
        connection_summary: "Fixture connection is healthy; activation is off",
        capabilities: [%{label: "Payments", state: "Available"}],
        dependencies: [],
        issues: [],
        obligations: []
      },
      %{
        id: "blocked",
        title: "Courier service",
        configured: true,
        desired: true,
        effective: false,
        connection_status: :error,
        connection_result: :error,
        connection_summary: "Fixture connection failed",
        capabilities: [%{label: "Dispatch", state: "Unavailable"}],
        dependencies: ["Branch delivery enabled"],
        issues: ["Dependency unavailable"],
        obligations: ["Finish accepted orders"]
      },
      %{
        id: "enabled",
        title: "Receipt service",
        configured: true,
        desired: true,
        effective: true,
        connection_status: :ok,
        connection_result: :ok,
        connection_summary: "Fixture connection is healthy",
        capabilities: [%{label: "Receipts", state: "Available"}],
        dependencies: ["Credentials valid"],
        issues: [],
        obligations: ["Complete pending receipts"]
      },
      %{
        id: "stale",
        title: "Loyalty service",
        configured: true,
        desired: true,
        effective: false,
        connection_status: :stale,
        connection_result: :ok,
        connection_summary: "Last fixture check is stale",
        capabilities: [%{label: "Rewards", state: "Unknown"}],
        dependencies: [],
        issues: ["Check the connection before activation"],
        obligations: []
      }
    ]
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="foundation-gallery" class="foundation-workspace space-y-6" data-density={@density}>
      <DelivestWeb.Staff.SubsectionNavigation.content_layout
        id="gallery-anchor-navigation"
        label={gettext("Sequential sections")}
        entries={[
          %{
            id: "gallery-anchor-first-link",
            label: gettext("First"),
            path: "#gallery-anchor-first",
            active: false
          },
          %{
            id: "gallery-anchor-second-link",
            label: gettext("Second"),
            path: "#gallery-anchor-second",
            active: false
          }
        ]}
      >
        <section id="gallery-anchor-first" tabindex="-1">
          <h2 id="gallery-anchor-first-heading" tabindex="-1">{gettext("First")}</h2>
        </section>
        <section id="gallery-anchor-second" tabindex="-1">
          <h2 id="gallery-anchor-second-heading" tabindex="-1">{gettext("Second")}</h2>
        </section>
      </DelivestWeb.Staff.SubsectionNavigation.content_layout>
      <section id="gallery-section-tabs-demo" class="staff-card bg-base-100 p-4">
        <h2 class="font-semibold">{gettext("Section tabs contract")}</h2>
        <div class="flex gap-2">
          <.button
            :for={mode <- 0..5}
            id={"gallery-tabs-mode-#{mode}"}
            type="button"
            phx-click="demo_tabs_mode"
            phx-value-mode={mode}
            variant="outline"
          >{mode}</.button>
        </div>
        <form id="gallery-tabs-form" phx-change="demo_tabs_change" phx-submit="demo_tabs_save">
          <DelivestWeb.Staff.SectionTabs.section_tabs
            id="gallery-demo-tabs-a"
            label={gettext("Demo sections")}
          >
            <:panel :if={@demo_tabs_mode == 5} key="third" label={gettext("Third")}>
              Third panel
            </:panel>
            <:panel :if={@demo_tabs_mode > 0} key="first" label={gettext("First")}>
              <.input
                id="gallery-tabs-required"
                name="required"
                value={@demo_tabs_draft["required"]}
                label={gettext("Required value")}
                required
              />
            </:panel>
            <:panel
              :if={@demo_tabs_mode > 1}
              key="second"
              label={gettext("Second")}
              errors={@demo_tabs_mode == 4}
            >
              <.input
                id="gallery-tabs-invalid"
                name="second"
                value={@demo_tabs_draft["second"]}
                label={gettext("Second value")}
                aria-invalid={to_string(@demo_tabs_mode == 4)}
              />
            </:panel>
            <:panel
              :if={@demo_tabs_mode > 2 and @demo_tabs_mode != 5}
              key="third"
              label={gettext("Third")}
            >
              Third panel
            </:panel>
          </DelivestWeb.Staff.SectionTabs.section_tabs>
          <.button id="gallery-tabs-submit" type="submit" variant="primary">{gettext("Submit")}</.button>
          <output id="gallery-tabs-saves">{@demo_tabs_saves}</output>
          <p :if={@demo_tabs_error} id="gallery-tabs-error" role="alert">{@demo_tabs_error}</p>
        </form>
        <DelivestWeb.Staff.SectionTabs.section_tabs
          id="gallery-demo-tabs-b"
          label={gettext("Independent sections")}
        >
          <:panel key="one" label={gettext("One")}>One panel</:panel>
          <:panel key="two" label={gettext("Two")}>Two panel</:panel>
        </DelivestWeb.Staff.SectionTabs.section_tabs>
      </section>
      <section id="gallery-report-period-demo" class="staff-card bg-base-100 p-4">
        <h2 class="font-semibold">{gettext("Report period contract")}</h2>
        <form id="gallery-report-period-form" class="flex flex-wrap items-center gap-2">
          <DelivestWeb.Staff.ReportPeriodFields.preset_period_fields
            id="gallery-report-period-select"
            name="period[period]"
            value="custom"
            options={[{gettext("Today"), "today"}, {gettext("Custom dates"), "custom"}]}
            from_name="period[from]"
            to_name="period[to]"
            from_value="2026-12-01"
            to_value="2026-12-29"
            calendar_id="gallery-report-period-calendar"
          />
        </form>
      </section>
      <.workspace_header
        id="gallery-header"
        title={page_title(@gallery_view)}
        scope="Network · Fixture data"
        description="Reusable staff page patterns"
      >
        <:primary>
          <.button
            variant="primary"
            id="gallery-primary"
            type="button"
            phx-click="open_panel"
          >New item</.button>
        </:primary>
      </.workspace_header>
      <.section_nav
        id="gallery-tabs"
        active={@gallery_view}
        items={
          Enum.map(
            ~w(queue list entity settings),
            &%{id: &1, label: String.capitalize(&1), path: "/staff/foundation-gallery?view=#{&1}"}
          )
        }
      />
      <.scope_switcher
        id="gallery-scope"
        scope={if(@list.scope == "network", do: "Network", else: "Demo branch")}
        query={@scope_query}
        options={scope_options(@list, @gallery_view, @scope_query)}
      />

      <section :if={@gallery_view == "queue"} id="gallery-queue" class="space-y-4">
        <.state_notice
          id="queue-freshness"
          kind={:status}
          title="Updated just now · Connection active"
        />
        <div class="grid gap-3 sm:grid-cols-2">
          <article class="rounded-box border border-base-300 bg-base-100 p-4">
            <h2 class="font-semibold">Order #1001</h2><.status_badge
              id="queue-status"
              label="Preparing"
              tone={:warning}
            /><p>Pickup · 12:30</p><.button
              variant="outline"
              type="button"
              phx-click="open_panel"
            >View order</.button>
          </article>
        </div>
        <.state_notice
          id="queue-disconnected-example"
          kind={:error}
          title="Connection lost · Reconnect before acting"
        />
      </section>

      <section :if={@gallery_view == "list"} id="gallery-list" class="space-y-4">
        <section
          id="gallery-component-variants"
          class="rounded-box border border-base-300 bg-base-100 p-4"
        >
          <h2 class="font-semibold">{gettext("Shared controls")}</h2>
          <div class="mt-3 flex flex-wrap gap-2">
            <.button id="gallery-button-primary" type="button" variant="primary">{gettext("Primary")}</.button>
            <.button id="gallery-button-outline" type="button" variant="outline">{gettext("Outline")}</.button>
            <.button id="gallery-button-danger" type="button" variant="danger">{gettext("Danger")}</.button>
            <.button
              id="gallery-button-icon"
              type="button"
              variant="icon"
              label={gettext("Open details")}
            >
              <.icon name="hero-information-circle" class="size-4" />
            </.button>
            <.button id="gallery-button-busy" type="button" variant="primary" busy>{gettext("Saving")}</.button>
            <.button id="gallery-button-disabled" type="button" disabled>{gettext("Unavailable")}</.button>
            <.button
              id="gallery-button-patch"
              type="button"
              variant="outline"
              patch={gallery_path("list", @list)}
            >{gettext("Keep list URL")}</.button>
          </div>
          <nav aria-label="Example modes" class="mt-3 flex gap-2">
            <.mode_choice id="gallery-mode-selected" patch={gallery_path("list", @list)} selected>
              {gettext("Current mode")}
            </.mode_choice>
            <.mode_choice id="gallery-mode-other" patch={gallery_path("list", @list)}>
              {gettext("Other mode with a longer label")}
            </.mode_choice>
          </nav>
          <form id="gallery-component-form" phx-submit="component_demo_save" class="mt-3 max-w-sm">
            <.input
              id="gallery-input-unit"
              name="quantity"
              type="number"
              label={gettext("Quantity")}
              hint={gettext("A whole number")}
              unit={gettext("pcs")}
              value="2"
            />
            <.input
              id="gallery-input-invalid"
              name="invalid"
              label={gettext("Invalid example")}
              hint={gettext("Check the value")}
              value=""
              errors={[gettext("Required")]}
            />
            <.input
              id="gallery-input-readonly"
              name="readonly"
              label={gettext("Read only")}
              value="Fixed"
              readonly
            />
            <.button
              id="gallery-component-save"
              type="submit"
              variant="primary"
              phx-disable-with={gettext("Saving...")}
            >
              {gettext("Save example")}
            </.button>
            <output id="gallery-component-saves">{@component_saves}</output>
          </form>
        </section>
        <div id="gallery-shadcn-combobox" class="rounded-box border border-base-300 bg-base-100 p-4">
          <h2 class="mb-2 text-sm font-medium">React Combobox pilot</h2>
          <div
            id="gallery-shadcn-combobox-root"
            phx-hook="ShadcnCombobox"
            phx-update="ignore"
            data-module={~p"/assets/js/shadcn_combobox.js"}
            data-selection={@shadcn_selection}
          >
          </div>
          <p id="gallery-shadcn-selection" role="status" class="mt-2 text-sm">
            {if @shadcn_selection,
              do: "Server selected: #{@shadcn_selection}",
              else: "No product selected"}
          </p>
        </div>
        <div id="gallery-density" class="flex gap-2">
          <.button
            variant="outline"
            type="button"
            phx-click="density"
            phx-value-value="normal"
            aria-pressed={@density == "normal"}
          >Normal</.button><.button
            variant="outline"
            type="button"
            phx-click="density"
            phx-value-value="compact"
            aria-pressed={@density == "compact"}
          >Compact</.button>
        </div>
        <.column_chooser
          id="gallery-columns"
          staff_id={to_string(@current_staff.id)}
          list_id="products"
          table_id="gallery-products-table"
          columns={@columns}
        />
        <.filter_bar
          id="product-filters"
          query={@list.query}
          reset_path="/staff/foundation-gallery?view=list"
        />
        <.data_table
          id="gallery-products"
          rows={@products}
          columns={@columns}
          selected={@list.selected}
          reset_path="/staff/foundation-gallery?view=list"
          empty_kind={ListState.empty_kind(length(@products), @list)}
          page={@list.page}
          per_page={@list.per_page}
          total={@total}
          pages={max(1, ceil(@total / @list.per_page))}
          page_path={fn page -> gallery_path("list", %{@list | page: page}) end}
          per_page_path={
            fn size -> gallery_path("list", ListState.change(@list, %{per_page: size})) end
          }
          sort_path={
            fn sort ->
              gallery_path(
                "list",
                ListState.change(@list, %{
                  sort: sort,
                  direction: if(@list.direction == "asc", do: "desc", else: "asc")
                })
              )
            end
          }
        >
          <:cell :let={row} key="status">
            <.status_badge
              id={"product-status-#{row.id}"}
              label={row.status}
              tone={if(row.status == "Active", do: :success, else: :warning)}
            />
          </:cell>
          <:action :let={row}>
            <.button
              variant="outline"
              id={"product-action-#{row.id}"}
              type="button"
              phx-click="open_panel"
              aria-label={"Preview #{row.name}"}
            >Preview</.button>
          </:action>
        </.data_table>
        <.bulk_action_bar
          id="gallery-bulk"
          count={ListState.selected_count(@list)}
          clear_event="clear_bulk_selection"
        >
          <.button
            variant="outline"
            id="gallery-bulk-request"
            type="button"
            phx-click="request_bulk"
          >Archive selected on this page</.button>
        </.bulk_action_bar>
        <p :if={@bulk_result} id="gallery-bulk-result" role="status">
          {length(@bulk_result)} fixture records accepted
        </p>
      </section>

      <section :if={@gallery_view == "entity"} id="gallery-entity" class="space-y-4">
        <.status_badge
          :if={@selected_product}
          id="entity-status"
          label={@selected_product.status}
          tone={if(@selected_product.status == "Active", do: :success, else: :warning)}
        />
        <h2 :if={@selected_product} class="text-xl font-semibold">{@selected_product.name}</h2>
        <p :if={@selected_product}>{@selected_product.price} · Food · Available in 2 branches</p>
        <.state_notice
          :if={is_nil(@selected_product)}
          id="entity-missing"
          kind={:error}
          title="Product not found"
        />
        <.form_section id="entity-details" title="Details" description="Key data and related records">
          <p>SKU: DEMO-001</p><p>Related categories: Pizza</p>
        </.form_section>
        <.state_notice id="entity-history" kind={:empty} title="No history yet" />
        <.editor_actions
          id="gallery-entity-actions"
          patch={@return_path}
          cancel_label="Back to list"
          readonly
        >
          <:leading>
            <.button id="open-product-picker" type="button" variant="outline" phx-click="open_picker">
              Select related products
            </.button>
          </:leading>
        </.editor_actions>
        <p id="picker-result" role="status">{length(@picker_ids)} related products selected</p>
      </section>

      <section :if={@gallery_view == "settings"} id="gallery-settings" class="space-y-6">
        <.form_section
          id="gallery-setting-variants"
          title={gettext("Settings row variants")}
          description={gettext("Fixture controls and display states")}
          layout="settings"
        >
          <.setting_row
            id="gallery-setting-field"
            control_id="gallery-setting-field-input"
            label={gettext("Quantity")}
            description={gettext("Whole units for the example")}
          >
            <:control :let={described_by}>
              <.input
                id="gallery-setting-field-input"
                name="gallery_quantity"
                type="number"
                value="2"
                hint={gettext("Enter a whole number")}
                unit={gettext("pcs")}
                errors={[gettext("Example validation error")]}
                aria-describedby={described_by}
              />
            </:control>
          </.setting_row>
          <.setting_row
            id="gallery-setting-select"
            variant="select"
            control_id="gallery-setting-select-input"
            label={gettext("Fulfillment mode")}
          >
            <:control :let={described_by}>
              <.input
                id="gallery-setting-select-input"
                name="gallery_mode"
                type="select"
                options={[{gettext("Delivery"), "Delivery"}, {gettext("Pickup"), "Pickup"}]}
                value="Delivery"
                aria-describedby={described_by}
              />
            </:control>
          </.setting_row>
          <.setting_row
            id="gallery-setting-composite"
            variant="composite"
            control_id="gallery-setting-composite-input"
            label={gettext("Opening window")}
            description={gettext("Set the beginning and the end")}
          >
            <:control :let={described_by}>
              <div
                role="group"
                aria-labelledby="gallery-setting-composite-label"
                class="flex flex-wrap gap-2"
              >
                <.input
                  id="gallery-setting-composite-input"
                  name="gallery_start"
                  type="time"
                  value="09:00"
                  aria-describedby={described_by}
                />
                <.input
                  id="gallery-setting-composite-end"
                  name="gallery_end"
                  type="time"
                  value="21:00"
                  aria-label={gettext("Closing time")}
                  aria-describedby={described_by}
                />
              </div>
            </:control>
          </.setting_row>
          <.setting_row
            id="gallery-setting-readonly"
            variant="readonly"
            label={gettext("Branch code")}
            description={gettext("Assigned when the branch is created")}
          >
            <:control :let={described_by}>
              <output aria-labelledby="gallery-setting-readonly-label" aria-describedby={described_by}>MSK1</output>
            </:control>
          </.setting_row>
        </.form_section>
        <.form
          for={@form}
          id="gallery-branch-form"
          phx-hook="FoundationDirty"
          data-dirty={to_string(FormState.dirty?(@form_state))}
          phx-change="validate"
          phx-submit="save"
          class="foundation-form"
        >
          <.error_summary id="branch-errors" errors={@form_state.errors} />
          <.form_section
            id="branch-general"
            title="Branch details"
            description="One save applies to this form"
          >
            <.input
              field={@form[:name]}
              id="branch-name"
              label="Name"
              disabled={not @form_state.writable?}
            />
            <.input
              field={@form[:code]}
              id="branch-code"
              label="Code"
              disabled={not @form_state.writable?}
            />
            <.input
              field={@form[:slug]}
              id="branch-slug"
              label="Slug"
              disabled={not @form_state.writable?}
            />
          </.form_section>
          <.form_actions id="branch-actions" state={@form_state}>
            <:recovery>
              <.button
                variant="outline"
                id="conflict-retry"
                type="button"
                phx-click="conflict_retry"
              >Review latest and retry</.button><.button
                variant="outline"
                id="conflict-reload"
                type="button"
                phx-click="conflict_reload"
              >Reload latest</.button>
            </:recovery>
          </.form_actions>
        </.form>
        <div id="gallery-baseline-forms" class="grid gap-6 xl:grid-cols-2">
          <.form
            for={@compact_form}
            id="gallery-baseline-compact-form"
            phx-change="baseline_compact_validate"
            phx-submit="baseline_compact_save"
            class="foundation-form space-y-4"
          >
            <.form_section
              id="gallery-baseline-compact-section"
              title="Baseline: Preorders and kitchen"
              description="Independent fixture form; one save never writes branch settings"
              layout="settings"
            >
              <.inputs_for :let={fulfillment} field={@compact_form[:fulfillment]}>
                <.setting_row
                  id="gallery-preorder-enabled-row"
                  variant="switch"
                  control_id={fulfillment[:preorder_enabled].id}
                  label="Allow preorders"
                  description="Customers can schedule a later order."
                >
                  <:control :let={described_by}>
                    <.input
                      field={fulfillment[:preorder_enabled]}
                      type="checkbox"
                      role="switch"
                      class="staff-switch"
                      aria-describedby={described_by}
                    />
                  </:control>
                </.setting_row>
                <div
                  :if={fulfillment[:preorder_enabled].value in [true, "true"]}
                  class="foundation-settings-rows"
                >
                  <.setting_row
                    id="gallery-preorder-closed-row"
                    variant="switch"
                    control_id={fulfillment[:preorder_when_closed].id}
                    label="Allow preorders outside order intake hours"
                  >
                    <:control :let={described_by}>
                      <.input
                        field={fulfillment[:preorder_when_closed]}
                        type="checkbox"
                        role="switch"
                        class="staff-switch"
                        aria-describedby={described_by}
                      />
                    </:control>
                  </.setting_row>
                  <.setting_row
                    id="gallery-preorder-days-row"
                    control_id={fulfillment[:preorder_days].id}
                    label="Maximum days in advance"
                    description="A value from 0 to 30 days."
                  >
                    <:control :let={described_by}>
                      <.input
                        field={fulfillment[:preorder_days]}
                        type="number"
                        min="0"
                        max="30"
                        unit="days"
                        aria-describedby={described_by}
                      />
                    </:control>
                  </.setting_row>
                </div>
                <input
                  :if={fulfillment[:preorder_enabled].value in [false, "false"]}
                  type="hidden"
                  name="preorder_draft[preorder_days]"
                  value={fulfillment[:preorder_days].value}
                />
                <input
                  :if={fulfillment[:preorder_enabled].value in [false, "false"]}
                  type="hidden"
                  name="preorder_draft[preorder_when_closed]"
                  value={fulfillment[:preorder_when_closed].value}
                />
              </.inputs_for>
              <.inputs_for :let={kitchen} field={@compact_form[:kitchen]}>
                <.setting_row
                  id="gallery-kitchen-enabled-row"
                  variant="switch"
                  control_id={kitchen[:enabled].id}
                  label="Kitchen works"
                >
                  <:control :let={described_by}>
                    <.input
                      field={kitchen[:enabled]}
                      type="checkbox"
                      role="switch"
                      class="staff-switch"
                      aria-describedby={described_by}
                    />
                  </:control>
                </.setting_row>
                <.setting_row
                  id="gallery-kitchen-lead-row"
                  control_id={kitchen[:lead_minutes].id}
                  label="Send to the kitchen, minutes before the time"
                >
                  <:control :let={described_by}>
                    <.input
                      field={kitchen[:lead_minutes]}
                      type="number"
                      min="0"
                      unit="minutes"
                      aria-describedby={described_by}
                    />
                  </:control>
                </.setting_row>
              </.inputs_for>
            </.form_section>
            <p :if={@compact_error} id="gallery-baseline-compact-error" role="alert">
              {@compact_error}
            </p>
            <.button variant="primary" type="submit">Save compact baseline</.button>
            <p
              id="gallery-baseline-compact-saved"
              role="status"
              data-preorder-enabled={
                @compact_saved && @compact_saved["fulfillment"]["preorder_enabled"]
              }
              data-preorder-days={@compact_saved && @compact_saved["fulfillment"]["preorder_days"]}
              data-kitchen-minutes={@compact_saved && @compact_saved["kitchen"]["lead_minutes"]}
            >
              {if @compact_saved, do: "Fixture saved", else: "Fixture not saved"}
            </p>
          </.form>

          <.form
            for={@frontpad_form}
            id="gallery-baseline-frontpad-form"
            phx-change="baseline_frontpad_validate"
            phx-submit="baseline_frontpad_save"
            class="foundation-form space-y-4"
          >
            <.form_section
              id="gallery-baseline-frontpad-section"
              title="Baseline: Frontpad long form"
              description="Independent fixture form; provider calls are never made"
            >
              <.inputs_for :let={frontpad} field={@frontpad_form[:frontpad]}>
                <.input
                  field={frontpad[:api_key]}
                  type="password"
                  value=""
                  autocomplete="new-password"
                  label="Frontpad API Key"
                />
                <.input field={frontpad[:affiliate]} type="text" label="Frontpad Branch ID" />
                <.input
                  field={frontpad[:price_override]}
                  type="checkbox"
                  label="Send discounted prices to Frontpad"
                />
                <.input field={frontpad[:delivery_article]} type="text" label="Delivery article" />
                <.input
                  field={frontpad[:sync_stops]}
                  type="checkbox"
                  label="Take the stop list from Frontpad"
                />
                <.input
                  field={frontpad[:status_reconciliation]}
                  type="checkbox"
                  label="Check Frontpad order status before closing"
                />
                <.inputs_for :let={statuses} field={frontpad[:statuses]}>
                  <.input field={statuses[:accepted]} type="text" label="Accepted status code" />
                  <.input field={statuses[:ready]} type="text" label="Ready status code" />
                </.inputs_for>
                <.inputs_for :let={payments} field={frontpad[:payments]}>
                  <.input field={payments[:cash]} type="text" label="Cash payment code" />
                  <.input field={payments[:card_offline]} type="text" label="Card payment code" />
                </.inputs_for>
                <.inputs_for :let={tags} field={frontpad[:tags]}>
                  <.input field={tags[:app]} type="text" label="App order mark" />
                  <.input field={tags[:paid_online]} type="text" label="Paid order mark" />
                </.inputs_for>
              </.inputs_for>
            </.form_section>
            <p :if={@frontpad_error} id="gallery-baseline-frontpad-error" role="alert">
              {@frontpad_error}
            </p>
            <.button variant="primary" type="submit">Save Frontpad baseline</.button>
            <p
              id="gallery-baseline-frontpad-saved"
              role="status"
              data-affiliate={@frontpad_saved && @frontpad_saved["frontpad"]["affiliate"]}
              data-ready-status={@frontpad_saved && @frontpad_saved["frontpad"]["statuses"]["ready"]}
            >
              {if @frontpad_saved, do: "Fixture saved", else: "Fixture not saved"}
            </p>
          </.form>
        </div>
        <div class="flex flex-wrap gap-2">
          <.button
            variant="outline"
            id="simulate-conflict"
            type="button"
            phx-click="simulate_conflict"
          >Simulate conflict</.button><.button
            variant="outline"
            id="simulate-read-only"
            type="button"
            phx-click="simulate_read_only"
          >Simulate view only</.button><.button
            variant="outline"
            id="simulate-server-error"
            type="button"
            phx-click="simulate_server_error"
          >Simulate server error</.button>
        </div>
        <h2 class="text-xl font-semibold">Integration states</h2>
        <.feature_card
          id="feature-example"
          title="Online payment"
          desired={@feature_desired}
          effective={false}
          reason="Payment provider unavailable"
        >
          <:action>
            <.button
              variant="outline"
              id="feature-toggle"
              type="button"
              phx-click="toggle_feature"
            >{if(
              @feature_desired,
              do: "Request disable",
              else: "Request enable"
            )}</.button>
          </:action>
        </.feature_card>
        <div id="integration-states" class="grid gap-4 md:grid-cols-2">
          <.integration_card
            :for={integration <- @integrations}
            id={"integration-#{integration.id}"}
            title={integration.title}
            scope="Branch"
            configured={integration.configured}
            desired={integration.desired}
            effective={integration.effective}
            connection_status={integration.connection_status}
            connection_summary={integration.connection_summary}
            capabilities={integration.capabilities}
            dependencies={integration.dependencies}
            issues={integration.issues}
            obligations={integration.obligations}
          >
            <:action>
              <.button
                :if={integration.connection_status != :checking}
                variant="outline"
                id={"check-connection-#{integration.id}"}
                type="button"
                phx-click="check_connection"
                phx-value-id={integration.id}
              >Check fixture connection</.button>
              <.button
                :if={integration.connection_status == :checking}
                variant="outline"
                id={"finish-connection-#{integration.id}"}
                type="button"
                phx-click="finish_connection_check"
                phx-value-id={integration.id}
              >Show fixture result</.button>
            </:action>
          </.integration_card>
        </div>
      </section>

      <.side_panel
        :if={@panel}
        id="gallery-panel"
        title="Quick preview"
        dirty={@panel_draft != @panel_saved}
      >
        <form id="gallery-panel-form" phx-change="panel_change" phx-submit="panel_save">
          <label for="gallery-panel-note">Quick note</label><input
            id="gallery-panel-note"
            name="note"
            value={@panel_draft}
            class="staff-input w-full"
          />
        </form><:actions>
          <.button
            variant="primary"
            type="button"
            phx-click="panel_save"
            disabled={@panel_draft == @panel_saved}
          >Save note</.button>
          <.button variant="outline" type="button" phx-click="close_panel">Close</.button>
        </:actions>
      </.side_panel>
      <.live_component
        :if={@picker_open}
        module={DelivestWeb.Staff.ProductLive.ProductPicker}
        id="gallery-product-picker"
        products={@products}
        selected_ids={@picker_ids}
        mode={:multiple}
        on_save={fn ids -> send(self(), {:picker_saved, ids}) end}
        on_cancel={fn -> send(self(), :picker_cancelled) end}
      />
      <.confirm_dialog
        :if={@form_state.confirmation == :cancel}
        id="discard-dialog"
        title="Discard changes?"
        message="Branch edits will be lost."
        action="Discard branch edits"
      />
      <.confirm_dialog
        :if={@panel_confirm}
        id="panel-discard-dialog"
        title="Discard quick note?"
        message="The unsaved note will be lost."
        action="Discard note"
        stay_event="stay_panel"
        action_event="discard_panel"
      />
      <.confirm_dialog
        :if={@form_state.confirmation == :leave}
        id="leave-dialog"
        title="Unsaved changes"
        message="Branch edits will be lost if you leave."
        action="Leave without saving"
        action_event="confirm_leave"
      />
      <.confirm_dialog
        :if={@form_state.confirmation == :reload}
        id="reload-dialog"
        title="Reload latest branch?"
        message="Your unsaved edits will be lost."
        action="Reload latest"
        action_event="confirm_reload"
      />
      <.confirm_dialog
        :if={@bulk_pending}
        id="bulk-dialog"
        title="Archive selected products?"
        message={"#{ListState.selected_count(@list)} fixture products on this page will be accepted."}
        action="Archive selected products"
        stay_event="cancel_bulk"
        action_event="confirm_bulk"
      />
    </div>
    """
  end

  def staff_header_compact_actions(assigns) do
    ~H"""
    <.button
      variant="outline"
      id="gallery-header-compact-action"
      type="button"
      class="staff-icon-button"
      aria-label="Open gallery panel"
      phx-click="open_panel"
    ><.icon name="hero-plus" class="size-4" /></.button>
    """
  end

  def staff_header_title_content(assigns) do
    ~H"""
    <span>{@page_title}</span>
    <span class="ml-2 text-xs font-normal" aria-hidden="true">Fixture</span>
    """
  end

  defp page_title("queue"), do: "Working queue"
  defp page_title("list"), do: "Products"
  defp page_title("entity"), do: "Product card"
  defp page_title("settings"), do: "Branch settings"
end
