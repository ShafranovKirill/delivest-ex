defmodule Mix.Tasks.Admin.InventoryTest do
  use ExUnit.Case, async: false

  setup_all do
    {:ok, inventory: Mix.Tasks.Admin.Inventory.snapshot()}
  end

  test "snapshot covers each source-backed staff element with a stable ID", %{
    inventory: inventory
  } do
    for register <-
          ~w(screens fields actions features_integrations background schema_census service_routes) do
      entries = Map.fetch!(inventory, register)
      ids = Enum.map(entries, & &1["id"])

      assert entries != [], "empty #{register} register"
      assert length(ids) == length(Enum.uniq(ids)), "duplicate IDs in #{register}"
      assert Enum.all?(entries, &(is_binary(&1["source"]) and &1["source"] != ""))
    end

    assert Enum.all?(
             inventory["screens"],
             &(&1["page_type"] in ~w(work_queue list entity settings))
           )

    assert Enum.all?(
             inventory["fields"],
             &(&1["owner"] && &1["canonical_form"] && &1["target_section"])
           )
  end

  test "known nested, guarded and scheduled sources retain their ownership evidence", %{
    inventory: inventory
  } do
    assert Enum.any?(inventory["fields"], fn field ->
             field["id"] ==
               "form:lib/delivest_web/live/staff/integration_live/frontpad/setup.ex:frontpad:api_key" and
               field["owner"] == "lib/delivest/integrations/frontpad/settings.ex"
           end)

    assert Enum.any?(inventory["screens"], fn screen ->
             screen["route"] == "LIVE /staff/b/:branch_slug/kitchen" and
               Enum.any?(screen["rights"]["session_hooks"], &String.contains?(&1, "orders.cook"))
           end)

    assert Enum.any?(inventory["background"], fn job ->
             job["id"] == "worker:Delivest.Oms.Workers.CartCleanupWorker" and
               String.contains?(job["frequency"], "daily") and
               Enum.any?(
                 job["producer_scheduler"],
                 &String.contains?(&1, "maintenance/registry.ex")
               )
           end)

    assert Enum.any?(inventory["background"], fn job ->
             job["id"] == "poller:Delivest.Integrations.Crm.StopPoller" and
               String.contains?(job["external_call"], "StopSync.clear_frontpad") and
               String.contains?(job["external_call"], "StopSync.sync")
           end)

    assert Enum.any?(inventory["fields"], fn field ->
             field["name_template"] == "modifiers[<dynamic>][]" and
               String.contains?(field["source"], "order_live/order_form.ex")
           end)

    assert Enum.any?(inventory["actions"], fn action ->
             String.contains?(action["id"], "cancel_order_modal.ex") and
               action["event"] == "confirm_cancel" and
               Enum.any?(
                 action["handler_clauses"] || [],
                 &String.contains?(&1, "order_live/orders.ex")
               )
           end)
  end

  test "branch persisted owners, transient queries and page classification are assigned", %{
    inventory: inventory
  } do
    fields = inventory["fields"]
    branch_form = "lib/delivest_web/live/staff/branch_live/branch_form_component.ex"

    assert Enum.any?(fields, fn field ->
             field["current_forms"] == [branch_form] and field["field"] == "name" and
               field["owner"] == "lib/delivest/identity/branch.ex" and
               String.contains?(field["required"], "validate_required") and
               "validate_length" in field["validation"]
           end)

    assert Enum.any?(fields, fn field ->
             field["current_forms"] == [branch_form] and field["field"] == "manual_rating" and
               field["owner"] == "lib/delivest/identity/branch/branch_info.ex" and
               "validate_number" in field["validation"]
           end)

    for name <- ~w(delivery pickup dine_in) do
      assert Enum.any?(fields, fn field ->
               field["current_forms"] == [branch_form] and field["field"] == name and
                 field["owner"] == "lib/delivest/identity/branch/fulfillment_settings.ex" and
                 field["default"] == "true"
             end),
             "missing fulfillment field #{name}"
    end

    assert Enum.any?(fields, fn field ->
             field["current_forms"] == [branch_form] and field["field"] == "lead_minutes" and
               field["owner"] == "lib/delivest/identity/branch/kitchen_settings.ex" and
               field["default"] == "90"
           end)

    assert Enum.any?(fields, fn field ->
             field["field"] == "q" and
               String.contains?(
                 field["source"],
                 "integration_live/frontpad/catalog_components.ex"
               ) and
               String.starts_with?(field["owner"], "transient search/query operation") and
               field["schema_field"] == nil and
               String.starts_with?(field["default"], "not applicable")
           end)

    assert Enum.any?(inventory["screens"], fn screen ->
             screen["route"] == "LIVE /staff/b/:branch_slug/delivery" and
               screen["page_type"] == "settings" and screen["variant"] == "hub"
           end)

    assert Enum.any?(inventory["screens"], fn screen ->
             screen["route"] == "LIVE /staff/branches/new" and
               screen["page_type"] == "settings"
           end)
  end

  test "intake and receipt controls resolve to their owning LiveView clauses", %{
    inventory: inventory
  } do
    for {event, owners} <- [
          {"intake_pause", ["branch_live/edit.ex", "order_live/orders.ex"]},
          {"intake_load", ["branch_live/edit.ex", "order_live/orders.ex"]},
          {"intake_resume", ["branch_live/edit.ex", "order_live/orders.ex"]},
          {"correct_receipt", ["order_live/orders.ex"]},
          {"refund_receipt", ["order_live/orders.ex"]}
        ] do
      assert [control] =
               Enum.filter(inventory["actions"], fn action ->
                 String.starts_with?(action["id"], "control:") and action["event"] == event
               end)

      clauses = control["handler_clauses"]
      assert length(clauses) == length(owners)

      for owner <- owners,
          do: assert(Enum.any?(clauses, &String.contains?(&1, "/#{owner}:#{event}:")))
    end
  end

  test "extracted Frontpad and order queue controls resolve to their route handlers", %{
    inventory: inventory
  } do
    for {source, event, receiver} <- [
          {"frontpad/catalog_components.ex", "accept_price", "integration_live/frontpad.ex"},
          {"frontpad/catalog_components.ex", "search", "integration_live/frontpad.ex"},
          {"frontpad/setup.ex", "save", "integration_live/frontpad.ex"},
          {"frontpad/stop_refresh.ex", "sync_stops", "integration_live/frontpad.ex"},
          {"order_card/queue.html.heex", "delete_click", "order_live/orders.ex"}
        ] do
      assert [control] =
               Enum.filter(inventory["actions"], fn action ->
                 String.starts_with?(action["id"], "control:") and action["event"] == event and
                   String.contains?(action["source"], source)
               end)

      assert control["handler_clauses"] != []

      assert Enum.all?(
               control["handler_clauses"],
               &String.contains?(&1, "/#{receiver}:#{event}:")
             )
    end
  end

  test "shared filter bars retain their source-backed search controls", %{inventory: inventory} do
    for source <-
          ~w(client_live/clients.ex staff_live/staffs.ex product_live/products.ex product_live/stop_list.ex receipt_live/index.ex finance_live/transactions.ex) do
      assert Enum.any?(inventory["fields"], fn field ->
               String.contains?(field["source"], source) and field["field"] == "search" and
                 String.starts_with?(field["binding"], "filter_bar:") and
                 String.starts_with?(field["owner"], "transient search/query operation")
             end),
             "missing shared search input for #{source}"
    end

    assert Enum.any?(inventory["fields"], fn field ->
             String.contains?(field["source"], "order_live/components/orders_toolbar.ex") and
               field["field"] == "search" and field["binding"] == "name:search" and
               field["owner"] == "order queue search/date/status filters"
           end)
  end

  test "banner stock routes, fields and actions target Marketing", %{inventory: inventory} do
    stock_routes =
      Enum.filter(inventory["screens"], &String.contains?(&1["route"], "/stocks"))

    assert length(stock_routes) == 3
    assert Enum.all?(stock_routes, &(&1["target_section"] == "Marketing"))

    stock_fields =
      Enum.filter(inventory["fields"], &String.contains?(&1["source"], "/stock_live/"))

    assert stock_fields != []
    assert Enum.all?(stock_fields, &(&1["target_section"] == "Marketing / Banners"))

    stock_actions =
      Enum.filter(inventory["actions"], &String.contains?(&1["source"], "/stock_live/"))

    assert stock_actions != []
    assert Enum.all?(stock_actions, &(&1["target_section"] == "Marketing"))
  end

  test "action identities survive comments and source line shifts" do
    task = Mix.Tasks.Admin.Inventory
    code = ~S|def handle_event("save", params, socket), do: {:noreply, socket}|
    with_comment = "# a comment before the clause\n\n" <> code

    assert task.stable_action_identity("staff/example.ex", "save", Code.string_to_quoted!(code)) ==
             task.stable_action_identity(
               "staff/example.ex",
               "save",
               Code.string_to_quoted!(with_comment)
             )

    opening = ~s(<button id="save-branch" phx-click="save">)
    wrapped = ~s(<button\n  id="save-branch" phx-click="save">)

    assert task.stable_control_identity("staff/example.ex", "save", opening, "Save") ==
             task.stable_control_identity("staff/example.ex", "save", wrapped, "Save")
  end
end
