defmodule DelivestWeb.Staff.MarketingLive.Index do
  import DelivestWeb.Staff.MarketingLive.Navigation
  use DelivestWeb, :live_view

  alias Delivest.{Features, Identity, Marketing, Segments}
  alias DelivestWeb.Staff.MarketingLive.{PolicyDraft, PolicyEditor, PolicyPreview, PolicyReport}

  on_mount {DelivestWeb.Hooks.Permission, "marketing.read"}

  @poll_duration 1_800_000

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
         draft: PolicyDraft.empty(),
         selected_branches: [],
         excluded_clients: [],
         excluded_segments: [],
         client_results: [],
         segment_results: [],
         client_search_form: to_form(%{"query" => ""}, as: :client_search),
         segment_search_form: to_form(%{"query" => ""}, as: :segment_search),
         exclusions_reset?: false,
         channels: ["in_app"],
         form: to_form(PolicyDraft.empty(), as: :policy)
       )
       |> stream(:policies, [])
       |> DelivestWeb.Staff.MarketingLive.Navigation.attach_refresh(:policies)}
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
      socket
      |> assign(
        navigation_branch: navigation_branch,
        poll_tokens: %{},
        poll_deadlines: %{},
        poll_counts: %{}
      )
      |> DelivestWeb.Staff.MarketingLive.Navigation.refresh_links(:policies)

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
               page_title: gettext("Marketing policies"),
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
        case {socket.assigns.can_manage,
              DelivestWeb.StaffBranchPath.prefill_branch_ids(params, socket.assigns.branches)} do
          {true, {:ok, selected_branches}} ->
            {:noreply,
             socket
             |> assign(
               page_title: gettext("New policy"),
               policy: nil,
               pending_delete: nil,
               report_open: false,
               promotions: [],
               preview: nil,
               step: 1,
               selected_branches: selected_branches,
               excluded_clients: [],
               excluded_segments: [],
               client_results: [],
               segment_results: [],
               client_search_form: to_form(%{"query" => ""}, as: :client_search),
               segment_search_form: to_form(%{"query" => ""}, as: :segment_search),
               exclusions_reset?: false,
               channels: ["in_app"],
               draft: PolicyDraft.empty(),
               form: to_form(PolicyDraft.empty(), as: :policy)
             )}

          {true, :error} ->
            {:noreply,
             socket
             |> put_flash(:error, gettext("Permission denied"))
             |> push_navigate(to: ~p"/staff/marketing/policies")}

          {false, _} ->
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

              draft = PolicyDraft.from_policy(policy, exclusions)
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
                 page_title:
                   if(action == :show,
                     do: policy.name,
                     else: gettext("Edit «%{name}»", name: policy.name)
                   ),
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
    clients = PolicyDraft.split_ids(attrs["excluded_client_ids"])
    segments = PolicyDraft.split_ids(attrs["excluded_segment_ids"])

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

  defp branch_path(path, nil), do: path

  defp branch_path(path, branch) do
    uri = URI.parse(path)
    query = uri.query |> then(&((&1 && URI.decode_query(&1)) || %{}))

    %{uri | query: URI.encode_query(Map.put(query, "branch", branch.slug))}
    |> URI.to_string()
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      navigation_label={gettext("Marketing areas")}
      subtitle={gettext("Customers")}
    >
      <:actions>
        <.button
          :if={@can_network_calculate and @live_action == :index}
          variant="outline"
          id="marketing-recalculate-now"
          type="button"
          phx-click="recalculate_marketing"
          phx-disable-with={gettext("Starting…")}
        >{if @calculation && @calculation.state in [:queued, :running],
          do: gettext("Check calculation"),
          else: gettext("Calculate rewards now")}</.button>
        <.button
          :if={@can_manage and @live_action == :index}
          variant="primary"
          navigate={branch_path(~p"/staff/marketing/new", @navigation_branch)}
        >{gettext("New policy")}</.button>
      </:actions>
      <:more_actions :if={@live_action == :index}>
        <.table_columns_menu
          id="marketing-policies"
          staff_id={to_string(@current_staff.id)}
          columns={[
            %{key: "column-0", label: gettext("Name")},
            %{key: "column-1", label: gettext("Status")},
            %{key: "column-2", label: gettext("Scope")},
            %{key: "column-3", label: gettext("Issued")}
          ]}
        />
      </:more_actions>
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
        links={@marketing_branch_links}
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
        <.button
          patch={branch_path(~p"/staff/marketing/policies", @navigation_branch)}
          variant={if(@deleted_filter, do: "outline", else: "primary")}
          class="staff-button-sm"
        >{gettext("Working list")}</.button>
        <.button
          patch={branch_path(~p"/staff/marketing/policies?deleted=1", @navigation_branch)}
          variant={if(@deleted_filter, do: "primary", else: "outline")}
          class="staff-button-sm"
        >{gettext("Deleted policies")}</.button>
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
        show_column_chooser={false}
        rows={@streams.policies}
      >
        <:col :let={{_id, policy}} key="column-0" label={gettext("Name")}>
          <.link
            navigate={branch_path(~p"/staff/marketing/#{policy.id}", @navigation_branch)}
            class="font-semibold hover:text-primary"
          >{policy.name}</.link>
        </:col>
        <:col :let={{_id, policy}} key="column-1" label={gettext("Status")}>
          <span class="staff-badge staff-badge-soft">{policy_status_label(policy)}</span>
        </:col>
        <:col :let={{_id, policy}} key="column-2" label={gettext("Scope")}>
          {PolicyEditor.scope_label(policy.scope)}
        </:col>
        <:col :let={{_id, policy}} key="column-3" label={gettext("Issued")}>
          {gettext("%{count} issues", count: policy.issued_count)}
        </:col>
        <:action :let={{_id, policy}}>
          <.button
            :if={@can_manage and policy.status in [:draft, :paused] and is_nil(policy.deleted_at)}
            variant="outline"
            navigate={branch_path(~p"/staff/marketing/#{policy.id}/edit", @navigation_branch)}
            class="staff-button-sm"
          >{gettext("Edit")}</.button>
        </:action>
      </.table>
      <.button
        :if={@live_action == :index and @policy_after}
        type="submit"
        variant="outline"
        id="marketing-more-policies"
        phx-click="more_policies"
      >{gettext("More policies")}</.button>

      <PolicyEditor.fields
        :if={@live_action in [:new, :edit]}
        branches={@branches}
        channels={@channels}
        client_results={@client_results}
        client_search_form={@client_search_form}
        current_staff={@current_staff}
        draft={@draft}
        excluded_clients={@excluded_clients}
        excluded_segments={@excluded_segments}
        exclusions_reset?={@exclusions_reset?}
        form={@form}
        live_action={@live_action}
        policy={@policy}
        promotion_search_form={@promotion_search_form}
        promotions={@promotions}
        segment_after={@segment_after}
        segment_results={@segment_results}
        segment_search_form={@segment_search_form}
        segments={@segments}
        selected_branches={@selected_branches}
        step={@step}
      />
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
              <.button
                :if={
                  @can_manage and @policy.status in [:draft, :paused] and
                    is_nil(Map.get(@policy, :deleted_at))
                }
                variant="outline"
                navigate={branch_path(~p"/staff/marketing/#{@policy.id}/edit", @navigation_branch)}
              >{gettext("Edit")}</.button>
              <.button
                :if={@can_delete and is_nil(Map.get(@policy, :deleted_at))}
                variant="outline"
                id="marketing-delete"
                type="button"
                phx-click="open_delete"
                class="text-error"
              >{gettext("Delete")}</.button>
              <.button
                :if={@can_report}
                variant="outline"
                id="marketing-report-toggle"
                type="button"
                phx-click="toggle_report"
                aria-controls="marketing-report-panel"
                aria-expanded={to_string(@report_open)}
              >{gettext("Report")}</.button>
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
              mode: PolicyEditor.initial_mode_label(@policy.initial_mode)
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
            <.button
              :if={@policy.status == :draft}
              variant="outline"
              id="marketing-preview"
              type="button"
              phx-click="preview"
              phx-disable-with={gettext("Starting…")}
            >{if @preview && @preview.status == :pending,
              do: gettext("Check calculation"),
              else: gettext("Calculate audience now")}</.button>
            <.button
              :if={@policy.status in [:draft, :paused]}
              type="submit"
              variant="primary"
              id="marketing-activate"
              phx-click="status"
              phx-value-action="activate"
            >{gettext("Activate")}</.button>
            <.button
              :if={@policy.status in [:active, :initializing]}
              type="submit"
              variant="outline"
              id="marketing-pause"
              phx-click="status"
              phx-value-action="pause"
            >{gettext("Pause")}</.button>
          </div>
          <PolicyPreview.result :if={@preview} preview={@preview} />
        </div>
        <PolicyReport.panel
          :if={@can_report and @report_open}
          branches={@branches}
          compare_ids={@compare_ids}
          comparison={@comparison}
          comparison_after={@comparison_after}
          comparison_policies={@comparison_policies}
          report={@report}
          report_form={@report_form}
        />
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
