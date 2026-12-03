defmodule DelivestWeb.Staff.MarketingLive.Index do
  import DelivestWeb.Staff.MarketingLive.Navigation
  use DelivestWeb, :live_view

  alias Delivest.{Features, Identity, Marketing, Segments}
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  on_mount {DelivestWeb.Hooks.Permission, "marketing.read"}

  @poll_duration 1_800_000

  @defaults %{
    "name" => "",
    "scope" => "branches",
    "segment_id" => "",
    "reward_branch_id" => "",
    "bonus_amount" => "",
    "promotion_id" => "",
    "inactivity_days" => "30",
    "reward_ttl_days" => "14",
    "attribution_days" => "7",
    "experiment_mode" => "none",
    "holdout_percent" => "0",
    "initial_mode" => "future_only",
    "message_title" => "",
    "message_body" => "",
    "max_issues" => "",
    "excluded_client_ids" => "",
    "excluded_segment_ids" => ""
  }

  @impl true
  def mount(_params, _session, socket) do
    staff = socket.assigns.current_staff

    if Features.enabled?("marketing_policies", :franchise) do
      report_filters = %{
        "from" => Date.add(Date.utc_today(), -29) |> Date.to_iso8601(),
        "to" => Date.utc_today() |> Date.to_iso8601(),
        "branch_id" => ""
      }

      segments =
        case Segments.list(staff, limit: 50) do
          {:ok, rows} -> rows
          _ -> []
        end

      branches =
        Enum.filter(
          socket.assigns.staff_branches,
          &Features.enabled?("marketing_policies", {:branch, &1.id})
        )

      {:ok,
       socket
       |> assign(
         page_title: gettext("Marketing policies"),
         current_branch: socket.assigns[:current_branch],
         navigation_branch: nil,
         can_manage: Identity.can?(staff, "marketing.manage"),
         can_delete: Identity.can?(staff, "marketing.delete"),
         can_report: Identity.can?(staff, "marketing.reports"),
         can_network_calculate:
           Identity.can?(staff, "marketing.manage") && Identity.can?(staff, "marketing.network"),
         calculation: nil,
         poll_tokens: %{},
         poll_deadlines: %{},
         poll_counts: %{},
         segments: segments,
         branches: branches,
         policy: nil,
         pending_delete: nil,
         deleted_filter: false,
         policy_empty: false,
         preview: nil,
         report: nil,
         report_open: false,
         comparison: nil,
         comparison_intent: nil,
         comparison_policies: [],
         comparison_after: nil,
         compare_ids: [],
         promotions: [],
         promotion_search_form: to_form(%{"query" => ""}, as: :promotion_search),
         step: 1,
         report_filters: report_filters,
         report_form: to_form(report_filters, as: :report),
         segment_after: length(segments) == 50 && List.last(segments).id,
         policy_after: nil,
         draft: @defaults,
         selected_branches: [],
         excluded_clients: [],
         excluded_segments: [],
         client_results: [],
         segment_results: [],
         client_search_form: to_form(%{"query" => ""}, as: :client_search),
         segment_search_form: to_form(%{"query" => ""}, as: :segment_search),
         exclusions_reset?: false,
         channels: ["in_app"],
         form: to_form(@defaults, as: :policy)
       )
       |> stream(:policies, [])}
    else
      {:ok, redirect(socket, to: ~p"/staff/branches/select")}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    staff = socket.assigns.current_staff

    navigation_branch =
      Enum.find(socket.assigns.staff_branches, &(&1.slug == params["branch"]))

    socket =
      assign(socket,
        navigation_branch: navigation_branch,
        poll_tokens: %{},
        poll_deadlines: %{},
        poll_counts: %{}
      )

    case socket.assigns.live_action do
      :index ->
        deleted_filter = params["deleted"] == "1"

        case Marketing.list(staff, if(deleted_filter, do: [deleted: :only], else: [])) do
          {:ok, policies} ->
            socket =
              if socket.assigns.can_network_calculate do
                case Marketing.calculation_status(staff) do
                  {:ok, status} -> assign(socket, calculation: status)
                  _ -> assign(socket, calculation: nil)
                end
              else
                assign(socket, calculation: nil)
              end

            {:noreply,
             socket
             |> assign(
               policy: nil,
               pending_delete: nil,
               deleted_filter: deleted_filter,
               policy_empty: policies == [],
               report_open: false,
               policy_after: length(policies) == 50 && List.last(policies).id
             )
             |> stream(:policies, policies, reset: true)
             |> poll(:calculation)}

          _ ->
            {:noreply, redirect(socket, to: ~p"/staff/branches/select")}
        end

      :new ->
        if socket.assigns.can_manage do
          {:noreply,
           socket
           |> assign(
             policy: nil,
             pending_delete: nil,
             report_open: false,
             promotions: [],
             preview: nil,
             step: 1,
             selected_branches: [],
             excluded_clients: [],
             excluded_segments: [],
             client_results: [],
             segment_results: [],
             client_search_form: to_form(%{"query" => ""}, as: :client_search),
             segment_search_form: to_form(%{"query" => ""}, as: :segment_search),
             exclusions_reset?: false,
             channels: ["in_app"],
             draft: @defaults,
             form: to_form(@defaults, as: :policy)
           )}
        else
          {:noreply,
           push_navigate(socket,
             to: branch_path(~p"/staff/marketing/policies", socket.assigns.navigation_branch)
           )}
        end

      action when action in [:show, :edit] ->
        case Marketing.get(staff, params["id"]) do
          {:ok, policy} ->
            if action == :edit and
                 (not socket.assigns.can_manage or policy.status not in [:draft, :paused] or
                    not is_nil(Map.get(policy, :deleted_at))) do
              {:noreply,
               push_navigate(socket,
                 to:
                   branch_path(
                     ~p"/staff/marketing/#{policy.id}",
                     socket.assigns.navigation_branch
                   )
               )}
            else
              exclusions =
                if action == :edit do
                  {:ok, saved} = Marketing.exclusions(staff, policy.id)
                  saved
                else
                  %{client_ids: [], segment_ids: [], clients: [], segments: []}
                end

              draft = policy_draft(policy, exclusions)
              {comparison_policies, comparison_after} = comparison_page(staff, policy.id)

              segments =
                if Enum.any?(socket.assigns.segments, &(&1.id == policy.segment_id)),
                  do: socket.assigns.segments,
                  else: [policy.segment | socket.assigns.segments]

              socket =
                if action == :show && policy.status == :draft && socket.assigns.can_manage &&
                     is_nil(Map.get(policy, :deleted_at)) do
                  case Marketing.preview_status(staff, policy.id) do
                    {:ok, preview} -> assign(socket, preview: preview)
                    _ -> assign(socket, preview: nil)
                  end
                else
                  assign(socket, preview: nil)
                end

              {:noreply,
               socket
               |> assign(
                 policy: policy,
                 pending_delete: nil,
                 report_open:
                   socket.assigns.report_open && socket.assigns.policy &&
                     socket.assigns.policy.id == policy.id,
                 report: nil,
                 comparison: nil,
                 comparison_intent: nil,
                 comparison_policies: comparison_policies,
                 comparison_after: comparison_after,
                 compare_ids: [policy.id],
                 promotions: promotions(staff, policy.reward_branch_id, policy.promotion),
                 step: 1,
                 segments: segments,
                 draft: draft,
                 selected_branches: Enum.map(policy.branches, & &1.id),
                 excluded_clients:
                   exclusion_choices(
                     exclusions.client_ids,
                     exclusions.clients,
                     gettext("Customer unavailable"),
                     &client_label/1
                   ),
                 excluded_segments:
                   exclusion_choices(
                     exclusions.segment_ids,
                     exclusions.segments,
                     gettext("Segment unavailable"),
                     & &1.name
                   ),
                 client_results: [],
                 segment_results: [],
                 client_search_form: to_form(%{"query" => ""}, as: :client_search),
                 segment_search_form: to_form(%{"query" => ""}, as: :segment_search),
                 exclusions_reset?: false,
                 channels: policy.channels,
                 form: to_form(draft, as: :policy)
               )
               |> poll(:preview)}
            end

          _ ->
            {:noreply,
             push_navigate(socket,
               to: branch_path(~p"/staff/marketing/policies", socket.assigns.navigation_branch)
             )}
        end
    end
  end

  @impl true
  def handle_event("choose_reward_branch", %{"policy" => params}, socket) do
    branch_changed? =
      Map.get(params, "reward_branch_id", socket.assigns.draft["reward_branch_id"]) !=
        socket.assigns.draft["reward_branch_id"]

    draft =
      socket.assigns.draft
      |> Map.merge(params)
      |> then(&if(branch_changed?, do: Map.put(&1, "promotion_id", ""), else: &1))

    {:noreply,
     assign(socket,
       draft: draft,
       form: to_form(draft, as: :policy),
       promotions:
         if(branch_changed?,
           do: promotions(socket.assigns.current_staff, draft["reward_branch_id"], nil),
           else: socket.assigns.promotions
         )
     )}
  end

  def handle_event("change", %{"policy" => params}, socket) do
    {:noreply, sync_audience(socket, params)}
  end

  def handle_event("next", %{"policy" => params}, socket) do
    socket = sync_audience(socket, params)
    draft = socket.assigns.draft

    {:noreply,
     socket
     |> assign(
       draft: draft,
       step: min(socket.assigns.step + 1, 5),
       form: to_form(draft, as: :policy),
       promotions: socket.assigns.promotions
     )}
  end

  def handle_event("search_promotions", %{"promotion_search" => %{"query" => query}}, socket) do
    branch_id = socket.assigns.draft["reward_branch_id"]
    selected_id = socket.assigns.draft["promotion_id"]

    selected =
      Enum.find(socket.assigns.promotions, fn {_name, id} -> id == selected_id end)

    found = promotions(socket.assigns.current_staff, branch_id, nil, query)

    options =
      if selected && not Enum.any?(found, fn {_name, id} -> id == selected_id end),
        do: [selected | found],
        else: found

    {:noreply,
     assign(socket,
       promotions: options,
       promotion_search_form: to_form(%{"query" => query}, as: :promotion_search)
     )}
  end

  def handle_event("back", _, socket),
    do: {:noreply, assign(socket, step: max(socket.assigns.step - 1, 1))}

  def handle_event(
        "search_excluded_clients",
        %{"client_search" => %{"query" => query}},
        %{assigns: %{can_manage: true, step: 4, live_action: action}} = socket
      )
      when action in [:new, :edit] do
    results =
      case Segments.search_eligible_clients(
             socket.assigns.current_staff,
             socket.assigns.draft["segment_id"],
             query,
             limit: 20
           ) do
        {:ok, clients} -> Enum.map(clients, &%{id: &1.id, label: client_label(&1)})
        _ -> []
      end

    {:noreply,
     assign(socket,
       client_results: results,
       client_search_form: to_form(%{"query" => query}, as: :client_search)
     )}
  end

  def handle_event(
        "search_excluded_segments",
        %{"segment_search" => %{"query" => query}},
        %{assigns: %{can_manage: true, step: 4, live_action: action}} = socket
      )
      when action in [:new, :edit] do
    results =
      case Marketing.search_exclusion_segments(
             socket.assigns.current_staff,
             socket.assigns.draft["segment_id"],
             query
           ) do
        {:ok, segments} -> Enum.map(segments, &%{id: &1.id, label: &1.name})
        _ -> []
      end

    {:noreply,
     assign(socket,
       segment_results: results,
       segment_search_form: to_form(%{"query" => query}, as: :segment_search)
     )}
  end

  def handle_event(
        "add_excluded_client",
        %{"id" => id},
        %{assigns: %{can_manage: true, step: 4, live_action: action}} = socket
      )
      when action in [:new, :edit],
      do: {:noreply, add_exclusion(socket, :excluded_clients, :client_results, id)}

  def handle_event(
        "add_excluded_segment",
        %{"id" => id},
        %{assigns: %{can_manage: true, step: 4, live_action: action}} = socket
      )
      when action in [:new, :edit],
      do: {:noreply, add_exclusion(socket, :excluded_segments, :segment_results, id)}

  def handle_event(
        "remove_excluded_client",
        %{"id" => id},
        %{assigns: %{can_manage: true, step: 4, live_action: action}} = socket
      )
      when action in [:new, :edit],
      do: {:noreply, remove_exclusion(socket, :excluded_clients, id)}

  def handle_event(
        "remove_excluded_segment",
        %{"id" => id},
        %{assigns: %{can_manage: true, step: 4, live_action: action}} = socket
      )
      when action in [:new, :edit],
      do: {:noreply, remove_exclusion(socket, :excluded_segments, id)}

  def handle_event(event, _, socket)
      when event in ~w(search_excluded_clients search_excluded_segments add_excluded_client add_excluded_segment remove_excluded_client remove_excluded_segment),
      do: {:noreply, socket}

  def handle_event("more_segments", _, socket) do
    case Segments.list(socket.assigns.current_staff,
           after: socket.assigns.segment_after,
           limit: 50
         ) do
      {:ok, rows} ->
        {:noreply,
         assign(socket,
           segments: socket.assigns.segments ++ rows,
           segment_after: length(rows) == 50 && List.last(rows).id
         )}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("more_policies", _, socket) do
    opts = [after: socket.assigns.policy_after]
    opts = if socket.assigns.deleted_filter, do: [{:deleted, :only} | opts], else: opts

    case Marketing.list(socket.assigns.current_staff, opts) do
      {:ok, rows} ->
        {:noreply,
         socket
         |> assign(policy_after: length(rows) == 50 && List.last(rows).id)
         |> stream(:policies, rows)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("toggle_branch", %{"id" => id}, socket)
      when socket.assigns.live_action == :new or
             (socket.assigns.live_action == :edit and is_nil(socket.assigns.policy.activated_at)) do
    selected = toggle(socket.assigns.selected_branches, id)

    {:noreply,
     socket
     |> assign(selected_branches: selected)
     |> clear_exclusions_if_selected()}
  end

  def handle_event("toggle_branch", _, socket), do: {:noreply, socket}

  def handle_event("toggle_channel", %{"id" => id}, socket) when id in ~w(in_app push sms) do
    channels = toggle(socket.assigns.channels, id)
    {:noreply, assign(socket, channels: channels)}
  end

  def handle_event("save", params, socket)
      when socket.assigns.can_manage and socket.assigns.live_action in [:new, :edit] do
    staff = socket.assigns.current_staff

    attrs =
      socket.assigns.draft
      |> Map.merge(Map.get(params, "policy", %{}))
      |> Map.put("channels", socket.assigns.channels)
      |> Map.put("expected_revision", socket.assigns.policy && socket.assigns.policy.revision)

    branches = if attrs["scope"] == "franchise", do: [], else: socket.assigns.selected_branches
    clients = split_ids(attrs["excluded_client_ids"])
    segments = split_ids(attrs["excluded_segment_ids"])

    result =
      if socket.assigns.policy do
        Marketing.update(staff, socket.assigns.policy.id, attrs, branches, clients, segments)
      else
        Marketing.create(staff, attrs, branches, clients, segments)
      end

    case result do
      {:ok, policy} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Policy saved"))
         |> push_navigate(
           to: branch_path(~p"/staff/marketing/#{policy.id}", socket.assigns.navigation_branch)
         )}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(draft: attrs, form: to_form(attrs, as: :policy))
         |> put_flash(
           :error,
           save_error(reason)
         )}
    end
  end

  def handle_event("save", _, socket), do: {:noreply, socket}

  def handle_event(
        "open_delete",
        _,
        %{assigns: %{live_action: :show, can_delete: true, policy: policy}} = socket
      )
      when not is_nil(policy) do
    if is_nil(Map.get(policy, :deleted_at)) do
      {:noreply,
       assign(socket,
         pending_delete: %{
           id: policy.id,
           name: policy.name,
           revision: policy.revision,
           started:
             policy.status != :draft or not is_nil(policy.activated_at) or policy.issued_count > 0
         }
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("open_delete", _, socket), do: {:noreply, socket}

  def handle_event("cancel_delete", _, socket),
    do: {:noreply, assign(socket, pending_delete: nil)}

  def handle_event(
        "confirm_delete",
        _,
        %{
          assigns: %{
            live_action: :show,
            can_delete: true,
            pending_delete: pending,
            policy: policy
          }
        } = socket
      )
      when not is_nil(pending) and not is_nil(policy) do
    if pending.id == policy.id do
      case Marketing.delete(socket.assigns.current_staff, pending.id, pending.revision) do
        {:ok, _kind} ->
          {:noreply,
           socket
           |> assign(pending_delete: nil)
           |> put_flash(:info, gettext("Policy deleted"))
           |> push_navigate(
             to: branch_path(~p"/staff/marketing/policies", socket.assigns.navigation_branch)
           )}

        {:error, :stale} ->
          socket = assign(socket, pending_delete: nil)

          socket =
            case Marketing.get(socket.assigns.current_staff, policy.id) do
              {:ok, fresh} -> assign(socket, policy: fresh)
              _ -> socket
            end

          {:noreply,
           put_flash(socket, :error, gettext("Policy changed. Review it before deleting again."))}

        {:error, _reason} ->
          {:noreply,
           socket
           |> assign(pending_delete: nil)
           |> put_flash(:error, gettext("Could not delete the policy."))}
      end
    else
      {:noreply, assign(socket, pending_delete: nil)}
    end
  end

  def handle_event("confirm_delete", _, socket), do: {:noreply, socket}

  def handle_event(
        "preview",
        _,
        %{
          assigns: %{
            live_action: :show,
            can_manage: true,
            policy: %{status: :draft, deleted_at: nil} = policy
          }
        } = socket
      ) do
    case Marketing.recalculate_preview(socket.assigns.current_staff, policy.id) do
      {:ok, preview} ->
        {:noreply, socket |> assign(preview: preview) |> reset_poll(:preview) |> poll(:preview)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Could not prepare the audience preview."))}
    end
  end

  def handle_event("preview", _, socket), do: {:noreply, socket}

  def handle_event(
        "recalculate_marketing",
        _,
        %{assigns: %{live_action: :index, can_network_calculate: true}} = socket
      ) do
    case Marketing.recalculate_now(socket.assigns.current_staff) do
      {:ok, status} ->
        {:noreply,
         socket |> assign(calculation: status) |> reset_poll(:calculation) |> poll(:calculation)}

      _ ->
        {:noreply, put_flash(socket, :error, gettext("Could not start reward calculation."))}
    end
  end

  def handle_event("recalculate_marketing", _, socket), do: {:noreply, socket}

  def handle_event("status", %{"action" => action}, %{assigns: %{policy: policy}} = socket)
      when action in ["activate", "pause"] and not is_nil(policy) and
             socket.assigns.can_manage and socket.assigns.live_action == :show and
             is_nil(policy.deleted_at) do
    result =
      if action == "activate",
        do: Marketing.activate(socket.assigns.current_staff, policy.id, policy.revision),
        else: Marketing.pause(socket.assigns.current_staff, policy.id, policy.revision)

    case result do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(policy: updated)
         |> put_flash(:info, gettext("Policy status updated"))}

      {:error, :preview_required} ->
        {:noreply,
         put_flash(socket, :error, gettext("Complete the audience preview before activation."))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Could not update the policy status."))}
    end
  end

  def handle_event("status", _, socket), do: {:noreply, socket}

  def handle_event(
        "report",
        %{"report" => filters},
        %{assigns: %{live_action: :show, can_report: true, policy: policy}} = socket
      )
      when not is_nil(policy) do
    case Marketing.report(socket.assigns.current_staff, policy.id, filters) do
      {:ok, report} ->
        {:noreply,
         socket
         |> assign(
           report: report,
           report_filters: filters,
           report_form: to_form(filters, as: :report)
         )
         |> reset_poll(:report)
         |> poll(:report)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Could not load the report."))}
    end
  end

  def handle_event("report", _, socket), do: {:noreply, socket}

  def handle_event(
        "recalculate_report",
        _,
        %{assigns: %{live_action: :show, can_report: true, policy: policy}} = socket
      )
      when not is_nil(policy) do
    filters = Map.merge(socket.assigns.report_filters, socket.assigns.report_form.params)

    case Marketing.recalculate_report(
           socket.assigns.current_staff,
           policy.id,
           filters
         ) do
      {:ok, report} ->
        {:noreply,
         socket
         |> assign(report: report, report_filters: filters)
         |> reset_poll(:report)
         |> poll(:report)}

      _ ->
        {:noreply, put_flash(socket, :error, gettext("Could not load the report."))}
    end
  end

  def handle_event("recalculate_report", _, socket), do: {:noreply, socket}

  def handle_event(
        "change_report",
        %{"report" => filters},
        %{assigns: %{can_report: true, live_action: :show, policy: policy}} = socket
      )
      when not is_nil(policy) do
    {:noreply,
     socket
     |> assign(
       report_form: to_form(filters, as: :report),
       report:
         if(socket.assigns.report && socket.assigns.report.status == :ready,
           do: socket.assigns.report
         ),
       comparison: nil,
       comparison_intent: nil
     )
     |> reset_poll(:report)
     |> reset_poll(:comparison)}
  end

  def handle_event("change_report", _, socket), do: {:noreply, socket}

  def handle_event(
        "toggle_report",
        _,
        %{assigns: %{can_report: true, live_action: :show, policy: policy}} = socket
      )
      when not is_nil(policy) do
    socket = assign(socket, report_open: not socket.assigns.report_open)

    {:noreply,
     if socket.assigns.report_open do
       socket |> poll(:report) |> poll(:comparison)
     else
       socket |> reset_poll(:report) |> reset_poll(:comparison)
     end}
  end

  def handle_event("toggle_report", _, socket), do: {:noreply, socket}

  def handle_event("toggle_compare", %{"id" => id}, socket) do
    ids = toggle(socket.assigns.compare_ids, id)

    {:noreply,
     socket
     |> assign(compare_ids: Enum.take(ids, 10), comparison: nil, comparison_intent: nil)
     |> reset_poll(:comparison)}
  end

  def handle_event(
        "more_comparison_policies",
        _,
        %{assigns: %{live_action: :show, comparison_after: after_id, policy: policy}} = socket
      )
      when is_binary(after_id) do
    case Marketing.list(socket.assigns.current_staff, after: after_id, limit: 50) do
      {:ok, rows} ->
        {:noreply,
         assign(socket,
           comparison_policies:
             socket.assigns.comparison_policies ++ Enum.reject(rows, &(&1.id == policy.id)),
           comparison_after: length(rows) == 50 && List.last(rows).id
         )}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("more_comparison_policies", _, socket), do: {:noreply, socket}

  def handle_event(
        "compare",
        _,
        %{assigns: %{live_action: :show, can_report: true, policy: policy}} = socket
      )
      when not is_nil(policy) do
    ids = socket.assigns.compare_ids
    filters = socket.assigns.report_filters

    case Marketing.compare_reports(
           socket.assigns.current_staff,
           ids,
           filters
         ) do
      {:ok, comparison} ->
        {:noreply,
         socket
         |> assign(comparison: comparison, comparison_intent: {ids, filters})
         |> reset_poll(:comparison)
         |> poll(:comparison)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Could not compare policies."))}
    end
  end

  def handle_event("compare", _, socket), do: {:noreply, socket}

  defp reset_poll(socket, kind) do
    assign(socket,
      poll_tokens: Map.delete(socket.assigns.poll_tokens, kind),
      poll_deadlines: Map.delete(socket.assigns.poll_deadlines, kind),
      poll_counts: Map.delete(socket.assigns.poll_counts, kind)
    )
  end

  defp calculation_label(%{state: :queued}), do: gettext("Calculation queued")
  defp calculation_label(%{state: :running}), do: gettext("Calculation in progress")
  defp calculation_label(%{state: :ready}), do: gettext("Calculation completed")
  defp calculation_label(%{state: :error}), do: gettext("Calculation failed")
  defp calculation_label(_), do: ""

  defp poll(socket, kind) do
    active? =
      case kind do
        :calculation ->
          socket.assigns.live_action == :index && socket.assigns.can_network_calculate &&
            socket.assigns.calculation && socket.assigns.calculation.state in [:queued, :running]

        :preview ->
          socket.assigns.live_action == :show && socket.assigns.can_manage &&
            socket.assigns.preview && socket.assigns.preview.status == :pending

        :report ->
          socket.assigns.live_action == :show && socket.assigns.can_report &&
            socket.assigns.report_open && socket.assigns.report &&
            socket.assigns.report.status == :pending

        :comparison ->
          socket.assigns.live_action == :show && socket.assigns.can_report &&
            socket.assigns.report_open && socket.assigns.comparison &&
            socket.assigns.comparison.status == :pending
      end

    if connected?(socket) && active? do
      now = System.monotonic_time(:millisecond)
      deadline = Map.get(socket.assigns.poll_deadlines, kind, now + @poll_duration)

      if now < deadline do
        token = Map.get(socket.assigns.poll_tokens, kind, make_ref())
        policy_id = socket.assigns.policy && socket.assigns.policy.id
        count = Map.get(socket.assigns.poll_counts, kind, 0)

        Process.send_after(
          self(),
          {:marketing_poll, kind, token, policy_id},
          if(count < 10, do: 1_500, else: 5_000)
        )

        assign(socket,
          poll_tokens: Map.put(socket.assigns.poll_tokens, kind, token),
          poll_deadlines: Map.put(socket.assigns.poll_deadlines, kind, deadline),
          poll_counts: Map.put(socket.assigns.poll_counts, kind, count + 1)
        )
      else
        reset_poll(socket, kind)
      end
    else
      socket
    end
  end

  @impl true
  def handle_info({:marketing_poll, kind, token, policy_id}, socket) do
    if Map.get(socket.assigns.poll_tokens, kind) == token &&
         (socket.assigns.policy && socket.assigns.policy.id) == policy_id &&
         System.monotonic_time(:millisecond) < Map.get(socket.assigns.poll_deadlines, kind, 0) do
      {:noreply, refresh_poll(socket, kind)}
    else
      {:noreply, socket}
    end
  end

  defp refresh_poll(socket, :calculation) do
    if socket.assigns.live_action == :index && socket.assigns.can_network_calculate do
      case Marketing.calculation_status(socket.assigns.current_staff) do
        {:ok, status} ->
          completed? =
            socket.assigns.calculation &&
              socket.assigns.calculation.state in [:queued, :running] && status.state == :ready

          socket = assign(socket, calculation: status)
          socket = if completed?, do: refresh_policy_list(socket), else: socket
          poll(socket, :calculation)

        _ ->
          socket |> assign(calculation: nil) |> reset_poll(:calculation)
      end
    else
      reset_poll(socket, :calculation)
    end
  end

  defp refresh_poll(socket, :preview) do
    if socket.assigns.live_action == :show && socket.assigns.can_manage &&
         socket.assigns.policy && socket.assigns.policy.status == :draft &&
         is_nil(socket.assigns.policy.deleted_at) do
      case Marketing.preview_status(socket.assigns.current_staff, socket.assigns.policy.id) do
        {:ok, preview} -> socket |> assign(preview: preview) |> poll(:preview)
        _ -> socket |> assign(preview: nil) |> reset_poll(:preview)
      end
    else
      reset_poll(socket, :preview)
    end
  end

  defp refresh_poll(socket, :report) do
    if socket.assigns.live_action == :show && socket.assigns.can_report &&
         socket.assigns.report_open && socket.assigns.report &&
         socket.assigns.report.status == :pending do
      case Marketing.report_status(
             socket.assigns.current_staff,
             socket.assigns.policy.id,
             socket.assigns.report.id
           ) do
        {:ok, report} -> socket |> assign(report: report) |> poll(:report)
        _ -> socket |> assign(report: nil) |> reset_poll(:report)
      end
    else
      reset_poll(socket, :report)
    end
  end

  defp refresh_poll(socket, :comparison) do
    if socket.assigns.live_action == :show && socket.assigns.can_report &&
         socket.assigns.report_open && socket.assigns.comparison &&
         socket.assigns.comparison.status == :pending && socket.assigns.comparison_intent do
      comparison = socket.assigns.comparison

      if comparison[:id] do
        case Marketing.comparison_status(socket.assigns.current_staff, comparison.id) do
          {:ok, result} ->
            socket |> assign(comparison: result) |> poll(:comparison)

          _ ->
            socket |> assign(comparison: nil, comparison_intent: nil) |> reset_poll(:comparison)
        end
      else
        refresh_comparison_members(socket)
      end
    else
      reset_poll(socket, :comparison)
    end
  end

  defp refresh_comparison_members(socket) do
    rows = socket.assigns.comparison.rows

    results =
      Enum.map(rows, fn row ->
        Marketing.report_status(socket.assigns.current_staff, row.policy_id, row.request_id)
      end)

    cond do
      Enum.any?(results, &(&1 == {:ok, nil} or match?({:error, _}, &1))) ->
        socket |> assign(comparison: nil, comparison_intent: nil) |> reset_poll(:comparison)

      Enum.all?(results, &match?({:ok, %{status: :ready}}, &1)) ->
        {ids, filters} = socket.assigns.comparison_intent

        case Marketing.compare_reports(socket.assigns.current_staff, ids, filters) do
          {:ok, %{status: :pending, rows: rows} = comparison}
          when is_list(rows) ->
            if comparison[:id] || Enum.any?(rows, &(&1.status == :pending)) do
              socket |> assign(comparison: comparison) |> poll(:comparison)
            else
              socket
              |> assign(comparison: nil, comparison_intent: nil)
              |> reset_poll(:comparison)
              |> put_flash(:error, gettext("Could not compare policies."))
            end

          {:ok, comparison} ->
            socket |> assign(comparison: comparison) |> poll(:comparison)

          _ ->
            socket |> assign(comparison: nil, comparison_intent: nil) |> reset_poll(:comparison)
        end

      true ->
        poll(socket, :comparison)
    end
  end

  defp refresh_policy_list(socket) do
    opts = if socket.assigns.deleted_filter, do: [deleted: :only], else: []

    case Marketing.list(socket.assigns.current_staff, opts) do
      {:ok, policies} ->
        socket
        |> assign(
          policy_empty: policies == [],
          policy_after: length(policies) == 50 && List.last(policies).id
        )
        |> stream(:policies, policies, reset: true)

      _ ->
        socket
    end
  end

  defp comparison_page(staff, current_id) do
    case Marketing.list(staff, limit: 50) do
      {:ok, rows} ->
        {Enum.reject(rows, &(&1.id == current_id)), length(rows) == 50 && List.last(rows).id}

      _ ->
        {[], nil}
    end
  end

  defp promotions(staff, branch_id, selected, query \\ "") do
    rows =
      case Marketing.available_promotions(staff, branch_id, query) do
        {:ok, values} -> values
        _ -> []
      end

    if selected && selected.branch_id == branch_id &&
         not Enum.any?(rows, &(elem(&1, 1) == selected.id)),
       do: [{selected.name, selected.id} | rows],
       else: rows
  end

  defp toggle(values, value),
    do: if(value in values, do: List.delete(values, value), else: values ++ [value])

  defp sync_audience(socket, params) do
    old = socket.assigns.draft
    draft = Map.merge(old, params)

    socket =
      socket
      |> assign(draft: draft, form: to_form(draft, as: :policy))

    if draft["segment_id"] != old["segment_id"] or draft["scope"] != old["scope"],
      do: clear_exclusions_if_selected(socket),
      else: socket
  end

  defp clear_exclusions_if_selected(socket) do
    had_exclusions? =
      socket.assigns.excluded_clients != [] or socket.assigns.excluded_segments != []

    socket
    |> assign(
      excluded_clients: [],
      excluded_segments: [],
      client_results: [],
      segment_results: [],
      exclusions_reset?: socket.assigns.exclusions_reset? or had_exclusions?
    )
    |> update_exclusion_draft()
  end

  defp add_exclusion(socket, selected_key, results_key, id) do
    selected = Map.fetch!(socket.assigns, selected_key)
    option = Enum.find(Map.fetch!(socket.assigns, results_key), &(&1.id == id))

    if option && length(selected) < 1000 && not Enum.any?(selected, &(&1.id == id)) do
      socket
      |> assign(selected_key, selected ++ [option])
      |> update_exclusion_draft()
    else
      socket
    end
  end

  defp remove_exclusion(socket, selected_key, id) do
    socket
    |> assign(selected_key, Enum.reject(Map.fetch!(socket.assigns, selected_key), &(&1.id == id)))
    |> update_exclusion_draft()
  end

  defp update_exclusion_draft(socket) do
    draft =
      socket.assigns.draft
      |> Map.put(
        "excluded_client_ids",
        Enum.map_join(socket.assigns.excluded_clients, "\n", & &1.id)
      )
      |> Map.put(
        "excluded_segment_ids",
        Enum.map_join(socket.assigns.excluded_segments, "\n", & &1.id)
      )

    assign(socket, draft: draft, form: to_form(draft, as: :policy))
  end

  defp exclusion_choices(ids, records, unavailable, label_fun) do
    labels = Map.new(records, &{&1.id, label_fun.(&1)})
    Enum.map(ids, &%{id: &1, label: Map.get(labels, &1, unavailable)})
  end

  defp client_label(client) do
    if is_binary(client.name) and client.name != "",
      do: "#{client.name} · #{client.phone}",
      else: client.phone
  end

  defp split_ids(nil), do: []
  defp split_ids(value), do: String.split(value, ~r/[\s,;]+/, trim: true)

  defp status_label(:draft), do: gettext("Draft")
  defp status_label(:initializing), do: gettext("Preparing audience")
  defp status_label(:active), do: gettext("Active")
  defp status_label(:paused), do: gettext("Paused")

  defp policy_status_label(policy) do
    if is_nil(Map.get(policy, :deleted_at)),
      do: status_label(policy.status),
      else: gettext("Removed")
  end

  defp save_error(:stale), do: gettext("Policy changed. Reload it before saving again.")

  defp save_error(:immutable_policy_scope),
    do: gettext("Scope and selected branches cannot change after the policy has started.")

  defp save_error(:immutable_initial_mode),
    do: gettext("The first-run audience cannot change after the policy has started.")

  defp save_error(:deleted), do: gettext("Deleted policies cannot be edited.")
  defp save_error(_), do: gettext("Could not save the policy. Check its fields and try again.")

  defp scope_label(:branches), do: gettext("Selected branches")
  defp scope_label(:franchise), do: gettext("Entire network")
  defp scope_label("branches"), do: scope_label(:branches)
  defp scope_label("franchise"), do: scope_label(:franchise)
  defp scope_label(_), do: gettext("Not selected")

  defp initial_mode_label(:future_only), do: gettext("Future participants only")
  defp initial_mode_label(:all_current), do: gettext("All current audience")
  defp initial_mode_label("future_only"), do: initial_mode_label(:future_only)
  defp initial_mode_label("all_current"), do: initial_mode_label(:all_current)
  defp initial_mode_label(_), do: gettext("Not selected")

  defp branch_label(branches, id) do
    Enum.find_value(branches, gettext("Branch unavailable"), fn branch ->
      branch.id == id && branch.name
    end)
  end

  defp policy_draft(policy, exclusions) do
    @defaults
    |> Map.merge(%{
      "name" => policy.name,
      "scope" => Atom.to_string(policy.scope),
      "segment_id" => policy.segment_id,
      "reward_branch_id" => policy.reward_branch_id,
      "bonus_amount" => policy.bonus_amount && to_string(policy.bonus_amount),
      "promotion_id" => policy.promotion_id || "",
      "inactivity_days" => to_string(policy.inactivity_days),
      "reward_ttl_days" => to_string(policy.reward_ttl_days),
      "attribution_days" => to_string(policy.attribution_days),
      "experiment_mode" => Atom.to_string(policy.experiment_mode),
      "holdout_percent" => to_string(policy.holdout_percent),
      "initial_mode" => Atom.to_string(policy.initial_mode),
      "message_title" => policy.message_title,
      "message_body" => policy.message_body,
      "max_issues" => (policy.max_issues && to_string(policy.max_issues)) || "",
      "excluded_client_ids" => Enum.join(exclusions.client_ids, "\n"),
      "excluded_segment_ids" => Enum.join(exclusions.segment_ids, "\n")
    })
  end

  defp branch_path(path, nil), do: path

  defp branch_path(path, branch) do
    uri = URI.parse(path)
    query = uri.query |> then(&((&1 && URI.decode_query(&1)) || %{}))

    %{uri | query: URI.encode_query(Map.put(query, "branch", branch.slug))}
    |> URI.to_string()
  end

  def staff_page_header(assigns) do
    title =
      case assigns.live_action do
        :new -> gettext("New policy")
        :show -> assigns.policy.name
        :edit -> gettext("Edit «%{name}»", name: assigns.policy.name)
        :index -> gettext("Marketing policies")
      end

    assigns = assign(assigns, :header_title, title)

    ~H"""
    <.page_header
      navigation_label={gettext("Marketing areas")}
      title={@header_title}
      subtitle={gettext("Customers")}
    >
      <:actions>
        <button
          :if={@can_network_calculate and @live_action == :index}
          id="marketing-recalculate-now"
          type="button"
          phx-click="recalculate_marketing"
          phx-disable-with={gettext("Starting…")}
          class="staff-button staff-button-outline"
        >{if @calculation && @calculation.state in [:queued, :running],
          do: gettext("Check calculation"),
          else: gettext("Calculate rewards now")}</button>
        <.link
          :if={@can_manage and @live_action == :index}
          navigate={branch_path(~p"/staff/marketing/new", @navigation_branch)}
          class="staff-button staff-button-primary"
        >{gettext("New policy")}</.link>
      </:actions>
    </.page_header>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <.navigation
        staff={@current_staff}
        branches={@staff_branches}
        branch={@navigation_branch}
        active={:policies}
        part={:branches}
      />

      <div
        :if={@can_network_calculate and @live_action == :index}
        id="marketing-calculation-panel"
        class="text-sm text-base-content/70"
      >
        <p>{gettext("Checks active policies and issues due rewards to eligible customers.")}</p>
        <p :if={@calculation} id="marketing-calculation-status" role="status" class="mt-1 font-medium">
          {calculation_label(@calculation)}
        </p>
      </div>

      <div :if={@live_action == :index} id="marketing-list-filter" class="flex flex-wrap gap-2">
        <.link
          patch={branch_path(~p"/staff/marketing/policies", @navigation_branch)}
          class={[
            "staff-button staff-button-sm",
            if(@deleted_filter, do: "staff-button-outline", else: "staff-button-primary")
          ]}
        >{gettext("Working list")}</.link>
        <.link
          patch={branch_path(~p"/staff/marketing/policies?deleted=1", @navigation_branch)}
          class={[
            "staff-button staff-button-sm",
            if(@deleted_filter, do: "staff-button-primary", else: "staff-button-outline")
          ]}
        >{gettext("Deleted policies")}</.link>
      </div>
      <.empty_state
        :if={@live_action == :index and @policy_empty}
        id="marketing-empty"
        title={
          if @deleted_filter,
            do: gettext("No deleted policies."),
            else: gettext("No working policies yet.")
        }
      />

      <.table
        :if={@live_action == :index}
        id="marketing-policies"
        rows={@streams.policies}
        show_column_chooser={false}
      >
        <:col :let={{_id, policy}} label={gettext("Name")}>
          <.link
            navigate={branch_path(~p"/staff/marketing/#{policy.id}", @navigation_branch)}
            class="font-semibold hover:text-primary"
          >{policy.name}</.link>
        </:col>
        <:col :let={{_id, policy}} label={gettext("Status")}>
          <span class="staff-badge staff-badge-soft">{policy_status_label(policy)}</span>
        </:col>
        <:col :let={{_id, policy}} label={gettext("Scope")}>{scope_label(policy.scope)}</:col>
        <:col :let={{_id, policy}} label={gettext("Issued")}>
          {gettext("%{count} issues", count: policy.issued_count)}
        </:col>
        <:action :let={{_id, policy}}>
          <.link
            :if={@can_manage and policy.status in [:draft, :paused] and is_nil(policy.deleted_at)}
            navigate={branch_path(~p"/staff/marketing/#{policy.id}/edit", @navigation_branch)}
            class="staff-button staff-button-outline staff-button-sm"
          >{gettext("Edit")}</.link>
        </:action>
      </.table>
      <button
        :if={@live_action == :index and @policy_after}
        id="marketing-more-policies"
        phx-click="more_policies"
        class="staff-button staff-button-outline"
      >{gettext("More policies")}</button>

      <section
        :if={@live_action in [:new, :edit]}
        id="marketing-policy-wizard"
        class="rounded-2xl border border-base-300 bg-base-100 text-base-content p-6 shadow-sm"
      >
        <p
          :if={@live_action == :edit and @policy.status == :paused}
          id="marketing-paused-edit-note"
          class="mb-4 rounded-xl border border-info/30 bg-info/10 p-4 text-sm"
        >
          {gettext(
            "Changes will apply to future issues. Previously issued rewards remain; this policy stays paused until you activate it."
          )}
        </p>
        <p
          :if={@live_action == :edit and not is_nil(@policy.activated_at)}
          id="marketing-immutable-note"
          class="mb-4 rounded-xl border border-base-300 bg-base-200 p-4 text-sm text-base-content/70"
        >
          {gettext(
            "Scope, selected branches, and first-run audience are fixed after the policy has started."
          )}
        </p>
        <p class="mb-4 text-sm text-base-content/60">{gettext("Step %{step} of 5", step: @step)}</p>
        <p
          :if={@exclusions_reset?}
          id="marketing-exclusions-reset"
          class="mb-4 rounded-xl bg-warning/10 p-3 text-sm text-base-content"
        >
          {gettext(
            "Exclusions were cleared because the audience or branches changed. Review them again."
          )}
        </p>
        <.form
          :if={@step == 1}
          for={@form}
          id="marketing-policy-audience"
          phx-change="change"
          data-staff-dirty
          phx-submit="next"
          class="grid gap-4 md:grid-cols-2"
        >
          <h2 class="md:col-span-2 text-lg font-semibold">{gettext("Audience")}</h2>
          <.input field={@form[:name]} type="text" label={gettext("Policy name")} required />
          <.input
            :if={@live_action == :new or is_nil(@policy.activated_at)}
            field={@form[:scope]}
            type="select"
            label={gettext("Scope")}
            options={[
              {gettext("Selected branches"), "branches"},
              {gettext("Entire network"), "franchise"}
            ]}
          />
          <div
            :if={@live_action == :edit and not is_nil(@policy.activated_at)}
            class="staff-field mb-2 w-full"
          >
            <span class="staff-field-label staff-label-text font-bold">{gettext("Scope")}</span>
            <p class="rounded-lg border border-base-300 bg-base-200 px-3 py-2 text-sm">
              {scope_label(@policy.scope)}
            </p>
          </div>
          <div class="staff-combobox-field min-w-0">
            <.input
              field={@form[:segment_id]}
              type="select"
              label={gettext("Audience segment")}
              options={[{gettext("Select a segment"), ""} | Enum.map(@segments, &{&1.name, &1.id})]}
            />
            <div
              id="marketing-segment-picker"
              phx-hook="StaffSelectCombobox"
              phx-update="ignore"
              data-module={~p"/assets/js/shadcn_combobox.js"}
              data-select={@form[:segment_id].id}
              data-label={gettext("Audience segment")}
              data-empty={gettext("Nothing found")}
            >
            </div>
          </div>
          <.link
            :if={@draft["segment_id"] != "" and Identity.can?(@current_staff, "segments.read")}
            navigate={~p"/staff/segments/#{@draft["segment_id"]}"}
            class="staff-link staff-link-primary"
          >
            {gettext("Open audience segment")}
          </.link>
          <button
            :if={@segment_after}
            type="button"
            id="marketing-more-segments"
            phx-click="more_segments"
            class="staff-button staff-button-outline"
          >{gettext("More segments")}</button>
          <div class="md:col-span-2 rounded-xl bg-base-200 p-4">
            <p class="mb-2 font-medium">{gettext("Policy branches")}</p>
            <div class="flex flex-wrap gap-2">
              <button
                :for={branch <- @branches}
                :if={@live_action == :new or is_nil(@policy.activated_at)}
                type="button"
                phx-click="toggle_branch"
                phx-value-id={branch.id}
                aria-pressed={to_string(branch.id in @selected_branches)}
                class={[
                  "rounded-full border px-3 py-1 text-sm transition",
                  branch.id in @selected_branches && "border-primary bg-primary/10 text-primary"
                ]}
              >{branch.name}</button>
              <span
                :for={branch <- (@policy && @policy.branches) || []}
                :if={@live_action == :edit and not is_nil(@policy.activated_at)}
                class="staff-badge staff-badge-outline"
              >{branch.name}</span>
            </div>
            <p class="mt-2 text-xs text-base-content/60">
              {gettext("A network-wide policy does not need selected branches.")}
            </p>
          </div>
          <button id="marketing-next-audience" class="staff-button staff-button-primary md:col-span-2">{gettext(
            "Next"
          )}</button>
        </.form>

        <div :if={@step == 2} class="space-y-4">
          <.form
            for={@form}
            id="marketing-policy-reward"
            phx-change="choose_reward_branch"
            data-staff-dirty
            phx-submit="next"
            class="grid gap-4 md:grid-cols-2"
          >
            <h2 class="md:col-span-2 text-lg font-semibold">{gettext("Reward")}</h2>
            <.input
              field={@form[:reward_branch_id]}
              type="select"
              label={gettext("Reward branch")}
              options={[{gettext("Select a branch"), ""} | Enum.map(@branches, &{&1.name, &1.id})]}
            />
            <.input
              field={@form[:bonus_amount]}
              type="number"
              label={gettext("Bonus points")}
              min="1"
            />
            <.input
              field={@form[:promotion_id]}
              type="select"
              label={gettext("Active personal promotion")}
              options={[{gettext("No promotion"), ""} | @promotions]}
            />
            <p class="md:col-span-2 text-xs text-base-content/60">
              {gettext("Choose one reward. A promo code expires with the policy reward.")}
            </p>
            <div class="md:col-span-2 flex gap-2">
              <button type="button" phx-click="back" class="staff-button staff-button-outline">{gettext(
                "Back"
              )}</button>
              <button id="marketing-next-reward" class="staff-button staff-button-primary">{gettext(
                "Next"
              )}</button>
            </div>
          </.form>
          <.form
            for={@promotion_search_form}
            id="marketing-promotion-search"
            phx-submit="search_promotions"
            class="flex gap-2"
          >
            <.input
              field={@promotion_search_form[:query]}
              type="text"
              label={gettext("Search promotions by name")}
            />
            <button class="staff-button staff-button-outline self-end">{gettext("Search")}</button>
          </.form>
        </div>

        <.form
          :if={@step == 3}
          for={@form}
          id="marketing-policy-message"
          phx-change="change"
          data-staff-dirty
          phx-submit="next"
          class="grid gap-4 md:grid-cols-2"
        >
          <h2 class="md:col-span-2 text-lg font-semibold">{gettext("Notification")}</h2>
          <div class="md:col-span-2">
            <p class="mb-2 font-medium">{gettext("Channels")}</p>
            <button
              :for={
                {id, title} <- [
                  {"in_app", gettext("On site")},
                  {"push", gettext("Browser push")},
                  {"native_push", gettext("Android push")},
                  {"sms", gettext("SMS (unavailable)")}
                ]
              }
              type="button"
              phx-click="toggle_channel"
              phx-value-id={id}
              aria-pressed={to_string(id in @channels)}
              class={[
                "mr-2 rounded-full border px-3 py-1 text-sm",
                id in @channels && "border-primary bg-primary/10 text-primary"
              ]}
            >{title}</button>
          </div>
          <.input field={@form[:message_title]} type="text" label={gettext("Message title")} required />
          <.input
            field={@form[:message_body]}
            type="textarea"
            label={gettext("Message body")}
            required
          />
          <div class="md:col-span-2 flex gap-2">
            <button type="button" phx-click="back" class="staff-button staff-button-outline">{gettext(
              "Back"
            )}</button>
            <button id="marketing-next-message" class="staff-button staff-button-primary">{gettext(
              "Next"
            )}</button>
          </div>
        </.form>

        <.form
          :if={@step == 4}
          for={@form}
          id="marketing-policy-limits"
          phx-change="change"
          data-staff-dirty
          phx-submit="next"
          class="grid gap-4 md:grid-cols-2"
        >
          <h2 class="md:col-span-2 text-lg font-semibold">{gettext("Limits and first run")}</h2>
          <.input
            field={@form[:inactivity_days]}
            type="number"
            min="1"
            label={gettext("Days since last completed order")}
            required
          />
          <.input
            field={@form[:reward_ttl_days]}
            type="number"
            min="1"
            label={gettext("Reward duration, days")}
            required
          />
          <.input
            field={@form[:attribution_days]}
            type="number"
            min="1"
            label={gettext("Observation window, days")}
            required
          />
          <.input
            :if={@live_action == :new or is_nil(@policy.activated_at)}
            field={@form[:experiment_mode]}
            type="select"
            label={gettext("Control group goal")}
            options={[
              {gettext("No control group"), "none"},
              {gettext("Measure message effect"), "message"},
              {gettext("Measure offer effect"), "offer"}
            ]}
          />
          <.input
            :if={@live_action == :new or is_nil(@policy.activated_at)}
            field={@form[:holdout_percent]}
            type="number"
            min="0"
            max="50"
            label={gettext("Control share, %")}
          />
          <p :if={@live_action == :edit and not is_nil(@policy.activated_at)} class="text-sm">
            {gettext("Control group")}: {@policy.experiment_mode}, {@policy.holdout_percent}%
          </p>
          <.input
            :if={@live_action == :new or is_nil(@policy.activated_at)}
            field={@form[:initial_mode]}
            type="select"
            label={gettext("First run")}
            options={[
              {gettext("Future participants only"), "future_only"},
              {gettext("All current audience"), "all_current"}
            ]}
          />
          <div
            :if={@live_action == :edit and not is_nil(@policy.activated_at)}
            class="staff-field mb-2 w-full"
          >
            <span class="staff-field-label staff-label-text font-bold">{gettext("First run")}</span>
            <p class="rounded-lg border border-base-300 bg-base-200 px-3 py-2 text-sm">
              {initial_mode_label(@policy.initial_mode)}
            </p>
          </div>
          <.input
            field={@form[:max_issues]}
            type="number"
            min="1"
            label={gettext("Issue limit (optional)")}
          />
          <div class="md:col-span-2 flex gap-2">
            <button type="button" phx-click="back" class="staff-button staff-button-outline">{gettext(
              "Back"
            )}</button>
            <button id="marketing-next-limits" class="staff-button staff-button-primary">{gettext(
              "Review"
            )}</button>
          </div>
        </.form>

        <div
          :if={@step == 4}
          id="marketing-exclusions"
          class="mt-6 grid gap-5 border-t border-base-300 pt-5 md:grid-cols-2"
        >
          <div class="space-y-3">
            <h3 class="font-semibold">{gettext("Exclude customers")}</h3>
            <.form
              for={@client_search_form}
              id="marketing-client-search"
              phx-submit="search_excluded_clients"
              class="flex items-end gap-2"
            >
              <.input
                field={@client_search_form[:query]}
                type="text"
                minlength="2"
                label={gettext("Search customers by name or phone")}
              />
              <button class="staff-button staff-button-outline">{gettext("Search")}</button>
            </.form>
            <p :if={@draft["segment_id"] == ""} class="text-sm text-base-content/60">
              {gettext("Choose an audience segment before searching.")}
            </p>
            <div id="marketing-client-results" class="flex flex-wrap gap-2">
              <button
                :for={client <- @client_results}
                type="button"
                phx-click="add_excluded_client"
                phx-value-id={client.id}
                class="staff-button staff-button-outline staff-button-sm"
              >{client.label}</button>
            </div>
            <.empty_state
              :if={@excluded_clients == []}
              class="py-3"
              title={gettext("No customers excluded")}
            />
            <.table
              :if={@excluded_clients != []}
              id="marketing-excluded-clients"
              rows={@excluded_clients}
            >
              <:col :let={client} label={gettext("Client")}>
                <button
                  type="button"
                  phx-click="remove_excluded_client"
                  phx-value-id={client.id}
                  aria-label={gettext("Remove %{name}", name: client.label)}
                  class="staff-button staff-button-ghost staff-button-sm text-error"
                >{client.label} ×</button>
              </:col>
            </.table>
          </div>
          <div class="space-y-3">
            <h3 class="font-semibold">{gettext("Exclude groups")}</h3>
            <.form
              for={@segment_search_form}
              id="marketing-segment-search"
              phx-submit="search_excluded_segments"
              class="flex items-end gap-2"
            >
              <.input
                field={@segment_search_form[:query]}
                type="text"
                minlength="2"
                label={gettext("Search groups by name")}
              />
              <button class="staff-button staff-button-outline">{gettext("Search")}</button>
            </.form>
            <div id="marketing-segment-results" class="flex flex-wrap gap-2">
              <button
                :for={segment <- @segment_results}
                type="button"
                phx-click="add_excluded_segment"
                phx-value-id={segment.id}
                class="staff-button staff-button-outline staff-button-sm"
              >{segment.label}</button>
            </div>
            <.empty_state
              :if={@excluded_segments == []}
              class="py-3"
              title={gettext("No groups excluded")}
            />
            <.table
              :if={@excluded_segments != []}
              id="marketing-excluded-segments"
              rows={@excluded_segments}
            >
              <:col :let={segment} label={gettext("Audience segment")}>
                <button
                  type="button"
                  phx-click="remove_excluded_segment"
                  phx-value-id={segment.id}
                  aria-label={gettext("Remove %{name}", name: segment.label)}
                  class="staff-button staff-button-ghost staff-button-sm text-error"
                >{segment.label} ×</button>
              </:col>
            </.table>
          </div>
        </div>

        <div :if={@step == 5} id="marketing-policy-review" class="space-y-4">
          <h2 class="text-lg font-semibold">
            {if @live_action == :edit,
              do: gettext("Review changes"),
              else: gettext("Review and enable")}
          </h2>
          <p>
            {gettext("Audience: %{segment} · %{scope}",
              segment:
                Enum.find_value(@segments, gettext("Not selected"), fn s ->
                  s.id == @draft["segment_id"] && s.name
                end),
              scope: scope_label(@draft["scope"])
            )}
          </p>
          <p>
            {gettext("Reward branch: %{branch}",
              branch:
                Enum.find_value(@branches, gettext("Not selected"), fn b ->
                  b.id == @draft["reward_branch_id"] && b.name
                end)
            )}
          </p>
          <p>
            {gettext("Initial audience: %{mode}", mode: initial_mode_label(@draft["initial_mode"]))}
          </p>
          <p>
            {gettext(
              "A preview is required before the first activation. Save the draft, run the preview, then enable the policy on its page."
            )}
          </p>
          <div class="flex gap-2">
            <button type="button" phx-click="back" class="staff-button staff-button-outline">{gettext(
              "Back"
            )}</button>
            <button
              id="marketing-save"
              type="button"
              phx-click="save"
              class="staff-button staff-button-primary"
            >{if @live_action ==
                   :edit,
                 do: gettext("Save changes"),
                 else: gettext("Save draft and continue")}</button>
          </div>
        </div>
      </section>

      <section :if={@live_action == :show and @policy} id="marketing-policy-detail" class="space-y-4">
        <.link
          :if={@policy.segment_id && Identity.can?(@current_staff, "segments.read")}
          navigate={~p"/staff/segments/#{@policy.segment_id}"}
          class="text-sm text-primary"
        >
          {gettext("Open audience segment")}
        </.link>
        <.link
          navigate={branch_path(~p"/staff/marketing/policies", @navigation_branch)}
          class="text-sm text-primary"
        >{gettext("← All policies")}</.link>
        <div class="rounded-2xl border border-base-300 bg-base-100 text-base-content p-6 shadow-sm">
          <div class="flex flex-wrap items-start justify-between gap-3">
            <div>
              <h2 class="text-2xl font-semibold">{@policy.name}</h2>
              <p class="text-sm text-base-content/60">
                {gettext("Status: %{status} · revision %{revision}",
                  status: policy_status_label(@policy),
                  revision: @policy.revision
                )}
              </p>
            </div>
            <div class="flex flex-wrap gap-2">
              <.link
                :if={
                  @can_manage and @policy.status in [:draft, :paused] and
                    is_nil(Map.get(@policy, :deleted_at))
                }
                navigate={branch_path(~p"/staff/marketing/#{@policy.id}/edit", @navigation_branch)}
                class="staff-button staff-button-outline"
              >{gettext("Edit")}</.link>
              <button
                :if={@can_delete and is_nil(Map.get(@policy, :deleted_at))}
                id="marketing-delete"
                type="button"
                phx-click="open_delete"
                class="staff-button staff-button-outline text-error"
              >{gettext("Delete")}</button>
              <button
                :if={@can_report}
                id="marketing-report-toggle"
                type="button"
                phx-click="toggle_report"
                aria-controls="marketing-report-panel"
                aria-expanded={to_string(@report_open)}
                class="staff-button staff-button-outline"
              >{gettext("Report")}</button>
            </div>
          </div>
          <p
            :if={not is_nil(Map.get(@policy, :deleted_at))}
            id="marketing-deleted-note"
            class="mt-4 rounded-xl border border-warning/40 bg-warning/10 p-3 text-sm"
          >
            {gettext(
              "This policy was removed from the working list. Its history, reports, and issued rewards remain available."
            )}
          </p>
          <p
            :if={
              @policy.status in [:active, :initializing] and @can_manage and
                is_nil(Map.get(@policy, :deleted_at))
            }
            id="marketing-active-edit-hint"
            class="mt-4 text-sm text-base-content/70"
          >
            {gettext("Pause this policy to change future issues.")}
          </p>
          <p class="mt-4 text-sm">
            {gettext(
              "After %{days} days without an order · reward valid for %{ttl} days · initial audience: %{mode}",
              days: @policy.inactivity_days,
              ttl: @policy.reward_ttl_days,
              mode: initial_mode_label(@policy.initial_mode)
            )}
          </p>
          <p
            :if={@policy.last_error}
            id="marketing-policy-error"
            class="mt-3 rounded-lg bg-warning/10 p-3 text-sm text-base-content"
          >
            {gettext("A reward could not be issued. Check that it is available.")}
          </p>
          <div
            :if={@can_manage and is_nil(Map.get(@policy, :deleted_at))}
            class="mt-5 flex flex-wrap gap-2"
          >
            <button
              :if={@policy.status == :draft}
              id="marketing-preview"
              type="button"
              phx-click="preview"
              phx-disable-with={gettext("Starting…")}
              class="staff-button staff-button-outline"
            >{if @preview && @preview.status == :pending,
              do: gettext("Check calculation"),
              else: gettext("Calculate audience now")}</button>
            <button
              :if={@policy.status in [:draft, :paused]}
              id="marketing-activate"
              phx-click="status"
              phx-value-action="activate"
              class="staff-button staff-button-primary"
            >{gettext("Activate")}</button>
            <button
              :if={@policy.status in [:active, :initializing]}
              id="marketing-pause"
              phx-click="status"
              phx-value-action="pause"
              class="staff-button staff-button-outline"
            >{gettext("Pause")}</button>
          </div>
          <div
            :if={@preview}
            id="marketing-preview-result"
            class="mt-4 rounded-xl bg-primary/10 p-4 text-sm"
          >
            <%= if @preview.status == :pending do %>
              {gettext("The audience preview is being calculated.")}
            <% else %>
              {gettext("Eligible customers: %{count}", count: @preview.eligible_clients)}. {gettext(
                "Bonus points: %{points}",
                points: @preview.bonus_points || gettext("Not applicable")
              )}. {gettext(
                "SMS cost: unknown (provider unavailable). Calculated: %{time}",
                time: @preview.counted_at
              )}.
            <% end %>
          </div>
        </div>
        <div
          :if={@can_report and @report_open}
          id="marketing-report-panel"
          class="rounded-2xl border border-base-300 bg-base-100 text-base-content p-6 shadow-sm"
        >
          <h3 class="text-lg font-semibold">{gettext("Report")}</h3>
          <.form
            for={@report_form}
            id="marketing-report-form"
            phx-change="change_report"
            phx-submit="report"
            class="mt-3 grid gap-3 sm:grid-cols-4"
          >
            <.input field={@report_form[:from]} type="date" calendar={false} label={gettext("From")} />
            <.input field={@report_form[:to]} type="date" calendar={false} label={gettext("To")} />
            <.calendar_control
              id="marketing-report-calendar"
              fields={[@report_form[:from].name, @report_form[:to].name]}
            />
            <.input
              field={@report_form[:branch_id]}
              type="select"
              label={gettext("Branch")}
              options={[{gettext("All branches"), ""} | Enum.map(@branches, &{&1.name, &1.id})]}
            />
            <button
              id="marketing-report"
              class="staff-button staff-button-outline self-end"
            >{gettext("Show")}</button>
          </.form>
          <button
            id="marketing-report-recalculate-now"
            type="button"
            phx-click="recalculate_report"
            phx-disable-with={gettext("Starting…")}
            class="staff-button staff-button-outline staff-button-sm mt-3"
          >{if @report && @report.status == :pending,
            do: gettext("Check calculation"),
            else: gettext("Calculate now")}</button>
          <p
            :if={@report && @report.status == :pending}
            id="marketing-report-pending"
            class="mt-4 rounded-xl bg-primary/10 p-4 text-sm"
          >
            {gettext("The report is being calculated.")}
          </p>
          <div
            :if={@report && @report.status == :ready}
            id="marketing-report-result"
            class="mt-4 space-y-5"
          >
            <p class="text-xs text-base-content/60">
              {gettext("Snapshot as of %{time}", time: @report.as_of)}
            </p>
            <div class="grid gap-3 sm:grid-cols-3">
              <p>{gettext("Issues: %{value}", value: @report.data["issued"])}</p><p>
                {gettext("Exclusions: %{value}", value: @report.data["excluded"])}
              </p>
              <p>{gettext("Linked orders: %{value}", value: @report.data["linked_orders"])}</p>
              <p>{gettext("Web orders: %{value}", value: @report.data["linked_web_orders"])}</p>
              <p>
                {gettext("Android orders: %{value}", value: @report.data["linked_android_orders"])}
              </p>
              <p>
                {gettext("Platform unknown: %{value}", value: @report.data["linked_unknown_orders"])}
              </p>
              <p>
                {gettext("Control assigned: %{value}",
                  value: get_in(@report.data, ["experiment", "control", "assigned"])
                )}
              </p>
              <p>
                {gettext("Treatment assigned: %{value}",
                  value: get_in(@report.data, ["experiment", "treatment", "assigned"])
                )}
              </p>
              <p>
                {gettext("Control buyers: %{value}",
                  value: get_in(@report.data, ["experiment", "control", "buyers"])
                )}
              </p>
              <p>
                {gettext("Treatment buyers: %{value}",
                  value: get_in(@report.data, ["experiment", "treatment", "buyers"])
                )}
              </p>
              <p>
                {gettext("Control conversion: %{value}%",
                  value:
                    round(
                      100 * (get_in(@report.data, ["experiment", "control", "conversion_share"]) || 0)
                    )
                )}
              </p>
              <p>
                {gettext("Treatment conversion: %{value}%",
                  value:
                    round(
                      100 *
                        (get_in(@report.data, ["experiment", "treatment", "conversion_share"]) || 0)
                    )
                )}
              </p>
              <p>
                {gettext("Control net revenue per guest: %{value}",
                  value:
                    OrderHelpers.money(
                      get_in(@report.data, ["experiment", "control", "net_revenue_per_assigned"]) || 0
                    )
                )}
              </p>
              <p>
                {gettext("Treatment net revenue per guest: %{value}",
                  value:
                    OrderHelpers.money(
                      get_in(@report.data, ["experiment", "treatment", "net_revenue_per_assigned"]) ||
                        0
                    )
                )}
              </p>
              <p>
                {gettext("Net revenue difference per assigned guest: %{value}",
                  value:
                    OrderHelpers.money(
                      get_in(@report.data, ["experiment", "net_revenue_difference_per_assigned"]) || 0
                    )
                )}
              </p>
              <p :if={get_in(@report.data, ["experiment", "uncertain"])}>
                {gettext("Small sample: the effect is uncertain")}
              </p>
              <p>
                {gettext("Returning customers: %{value}", value: @report.data["returned_clients"])}
              </p>
              <p>
                {gettext("Net revenue after refunds: %{value}",
                  value: OrderHelpers.money(@report.data["linked_net_revenue"])
                )}
              </p>
              <p>
                {gettext("Redeemed promo codes: %{value}", value: @report.data["promo_redemptions"])}
              </p>
              <p>
                {gettext("Recorded discount: %{value}",
                  value: OrderHelpers.money(@report.data["recorded_promo_discount"])
                )}
              </p>
              <p>{gettext("Points issued: %{value}", value: @report.data["bonus_points_issued"])}</p>
              <p>{gettext("Points spent: unknown (spending is not linked to this reward)")}</p>
              <p>{gettext("Clicks: %{value}", value: @report.data["clicked_notices"])}</p>
              <p>{gettext("On-site cards: %{value}", value: @report.data["in_app_available"])}</p>
              <p>
                {gettext("Push accepted by transport: %{value}",
                  value: @report.data["push_provider_accepted"]
                )}
              </p>
              <p>{gettext("Push outcome unknown: %{value}", value: @report.data["push_unknown"])}</p>
              <p>{gettext("Push skipped: %{value}", value: @report.data["push_skipped"])}</p>
              <p>
                {gettext("Android push accepted by provider: %{value}",
                  value: @report.data["native_push_provider_accepted"]
                )}
              </p>
              <p>
                {gettext("Android push outcome unknown: %{value}",
                  value: @report.data["native_push_unknown"]
                )}
              </p>
              <p>
                {gettext("Android push skipped: %{value}",
                  value: @report.data["native_push_skipped"]
                )}
              </p>
              <p>{gettext("SMS unavailable: %{value}", value: @report.data["sms_unavailable"])}</p>
            </div>
            <.table id="marketing-report-daily" rows={@report.data["series"] || []}>
              <:col :let={day} label={gettext("Date")}>{day["day"]}</:col>
              <:col :let={day} label={gettext("Issues")} numeric>{day["issued"]}</:col>
              <:col :let={day} label={gettext("Orders")} numeric>{day["linked_orders"]}</:col>
              <:col :let={day} label={gettext("Revenue")} numeric>
                {OrderHelpers.money(day["linked_net_revenue"])}
              </:col>
            </.table>
          </div>
          <div id="marketing-compare" class="mt-6 border-t pt-4">
            <h4 class="font-medium">{gettext("Compare policies")}</h4>
            <p class="text-xs text-base-content/60">
              {gettext("Select up to 10 policies. The current policy is included.")}
            </p>
            <div class="mt-2 flex flex-wrap gap-2">
              <button
                :for={other <- @comparison_policies}
                type="button"
                phx-click="toggle_compare"
                phx-value-id={other.id}
                class={[
                  "rounded-full border px-3 py-1 text-sm",
                  other.id in @compare_ids && "border-primary bg-primary/10"
                ]}
              >
                {other.name}
              </button>
            </div>
            <button
              :if={@comparison_after}
              id="marketing-more-comparison-policies"
              type="button"
              phx-click="more_comparison_policies"
              class="staff-button staff-button-outline mt-3"
            >{gettext("More policies")}</button>
            <button
              id="marketing-compare-run"
              type="button"
              phx-click="compare"
              phx-disable-with={gettext("Starting…")}
              class="staff-button staff-button-outline mt-3"
            >{gettext("Compare")}</button>
            <p
              :if={@comparison && @comparison.status == :pending}
              id="marketing-compare-pending"
              class="mt-3 text-sm"
            >
              {gettext("The comparison is being calculated.")}
            </p>
            <div
              :if={@comparison && @comparison.status == :ready}
              id="marketing-compare-result"
              class="mt-3 space-y-3 text-sm"
            >
              <p>
                {gettext("Snapshot as of %{time}. Shared orders are counted once.",
                  time: @comparison.as_of
                )}
              </p>
              <p>
                {gettext("Linked orders: %{orders} · net revenue after refunds: %{revenue}",
                  orders: @comparison.data["linked_orders"],
                  revenue: OrderHelpers.money(@comparison.data["linked_net_revenue"])
                )}
              </p>
              <.table id="marketing-compare-daily" rows={@comparison.data["series"] || []}>
                <:col :let={day} label={gettext("Date")}>{day["day"]}</:col>
                <:col :let={day} label={gettext("Orders")} numeric>{day["linked_orders"]}</:col>
                <:col :let={day} label={gettext("Revenue")} numeric>
                  {OrderHelpers.money(day["linked_net_revenue"])}
                </:col>
              </.table>
              <h5 class="font-medium">{gettext("Return branch")}</h5>
              <.table id="marketing-compare-branches" rows={@comparison.data["return_branches"] || []}>
                <:col :let={branch} label={gettext("Branch")}>
                  {branch_label(@branches, branch["branch_id"])}
                </:col>
                <:col :let={branch} label={gettext("Orders")} numeric>{branch["linked_orders"]}</:col>
                <:col :let={branch} label={gettext("Revenue")} numeric>
                  {OrderHelpers.money(branch["linked_net_revenue"])}
                </:col>
              </.table>
            </div>
          </div>
          <p class="mt-3 text-xs text-base-content/60">
            {gettext(
              "Orders in the observation window are associated with the reward; this does not prove additional sales. Delivery without provider confirmation has an unknown outcome."
            )}
          </p>
        </div>
      </section>
      <DelivestWeb.Staff.Confirmation.dialog
        :if={@pending_delete}
        id="marketing-delete-dialog"
        focus_return_id="marketing-delete"
        title={gettext("Delete «%{name}»?", name: @pending_delete.name)}
        message={
          if @pending_delete.started,
            do:
              gettext(
                "The policy will stop and disappear from the working list. History, reports, and issued rewards will remain."
              ),
            else: gettext("This draft will be deleted permanently.")
        }
        action={gettext("Delete")}
        pending_label={gettext("Deleting...")}
        cancel={gettext("Cancel")}
        stay_event="cancel_delete"
        action_event="confirm_delete"
      />
    </div>
    """
  end
end
