defmodule DelivestWeb.Staff.LogLive.EventText do
  use Gettext, backend: DelivestWeb.Gettext

  alias Delivest.Audit.Event
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  def describe(%Event{action: "order.status_changed", metadata: metadata} = event) do
    gettext("Order %{subject}: %{from} → %{to}",
      subject: subject(event),
      from: OrderHelpers.status_label(metadata["from"]),
      to: OrderHelpers.status_label(metadata["to"])
    )
    |> with_reason(metadata["reason"])
  end

  def describe(%Event{action: "product.bulk_applied", metadata: metadata} = event) do
    gettext(
      "Product operations in «%{subject}»: created %{created}, updated %{updated}, skipped %{skipped}",
      subject: subject(event),
      created: metadata["created"],
      updated: metadata["updated"],
      skipped: metadata["skipped"]
    )
  end

  def describe(%Event{action: "storefront.maintenance_changed", metadata: metadata} = event) do
    scope =
      if metadata["scope"] == "franchise",
        do: gettext("entire franchise"),
        else: subject(event)

    if metadata["enabled"] == true,
      do: gettext("Maintenance enabled for %{scope}", scope: scope),
      else: gettext("Maintenance disabled for %{scope}", scope: scope)
  end

  def describe(%Event{} = event) do
    text(event.action, %{
      subject: subject(event),
      changes: changes(event.metadata),
      error: format_value(event.metadata["error"])
    })
  end

  def actor(%Event{actor_type: :staff, actor_name: name}),
    do: gettext("Staff %{name}", name: name)

  def actor(%Event{actor_type: :client, actor_name: name}),
    do: gettext("Client %{name}", name: name)

  def actor(%Event{actor_type: :guest}), do: gettext("Guest")
  def actor(%Event{actor_type: :system}), do: gettext("System")

  def subject_types do
    [
      {"order", gettext("Orders")},
      {"product", gettext("Products")},
      {"category", gettext("Categories")},
      {"product_tag", gettext("Product tags")},
      {"stock", gettext("Banners")},
      {"promotion", gettext("Discounts & promo codes")},
      {"client", gettext("Clients")},
      {"staff", gettext("Staff")},
      {"role", gettext("Roles")},
      {"branch", gettext("Branches")}
    ]
  end

  def action_groups(actions) do
    sections = Map.new(subject_types())

    actions
    |> Enum.group_by(&(&1 |> String.split(".") |> hd()))
    |> Enum.map(fn {section, actions} ->
      label = Map.get(sections, section_type(section), section)
      {label, Enum.map(actions, &{verb(&1), &1})}
    end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp section_type("promo_code"), do: "promotion"
  defp section_type(section), do: section

  defp verb(action) do
    case action |> String.split(".") |> List.last() do
      "created" -> gettext("Created")
      "updated" -> gettext("Edited")
      "deleted" -> gettext("Deleted")
      "bulk_applied" -> gettext("Applied")
      "details_changed" -> gettext("Details changed")
      "sent_to_crm" -> gettext("Sent to CRM")
      "status_changed" -> gettext("Status changed")
      "crm_status_changed" -> gettext("Status changed in CRM")
      "frontpad_reconciled" -> gettext("Checked in Frontpad")
      "crm_failed" -> gettext("Not sent to CRM")
      "issued" -> gettext("Code issued")
      "revoked" -> gettext("Code revoked")
      "password_changed" -> gettext("Password changed")
      "logged_in" -> gettext("Signed in")
      "logged_out" -> gettext("Signed out")
      other -> other
    end
  end

  defp text("order.created", b), do: gettext("Order %{subject} created", b)
  defp text("order.updated", b), do: gettext("Order %{subject} edited", b)
  defp text("order.details_changed", b), do: gettext("Order %{subject} changed: %{changes}", b)
  defp text("order.deleted", b), do: gettext("Order %{subject} deleted", b)
  defp text("order.sent_to_crm", b), do: gettext("Order %{subject} sent to CRM", b)

  defp text("order.crm_status_changed", b),
    do: gettext("Order %{subject} status changed in CRM: %{changes}", b)

  defp text("order.frontpad_reconciled", b),
    do: gettext("Order %{subject} checked in Frontpad: %{changes}", b)

  defp text("order.crm_failed", b), do: gettext("Order %{subject} not sent to CRM: %{error}", b)
  defp text("order.crm_cancel", b), do: gettext("Order %{subject} cancelled in CRM", b)
  defp text("order.crm_update", b), do: gettext("Order %{subject} updated in CRM", b)

  defp text("order.crm_cancel_failed", b),
    do: gettext("Order %{subject} not cancelled in CRM: %{error}", b)

  defp text("order.crm_update_failed", b),
    do: gettext("Order %{subject} not updated in CRM: %{error}", b)

  defp text("product.created", b), do: gettext("Product «%{subject}» created", b)
  defp text("product.updated", b), do: gettext("Product «%{subject}» edited", b)

  defp text("product.deleted", b), do: gettext("Product «%{subject}» deleted", b)

  defp text("product_tag.created", b), do: gettext("Tag «%{subject}» created", b)
  defp text("product_tag.updated", b), do: gettext("Tag «%{subject}» edited", b)
  defp text("product_tag.deleted", b), do: gettext("Tag «%{subject}» deleted", b)

  defp text("category.created", b), do: gettext("Category «%{subject}» created", b)
  defp text("category.updated", b), do: gettext("Category «%{subject}» edited", b)
  defp text("category.deleted", b), do: gettext("Category «%{subject}» deleted", b)

  defp text("stock.created", b), do: gettext("Banner «%{subject}» created", b)
  defp text("stock.updated", b), do: gettext("Banner «%{subject}» edited", b)
  defp text("stock.deleted", b), do: gettext("Banner «%{subject}» deleted", b)

  defp text("promotion.created", b), do: gettext("Promotion «%{subject}» created", b)
  defp text("promotion.updated", b), do: gettext("Promotion «%{subject}» edited", b)
  defp text("promotion.deleted", b), do: gettext("Promotion «%{subject}» deleted", b)
  defp text("promo_code.issued", b), do: gettext("Promo code %{subject} issued", b)
  defp text("promo_code.revoked", b), do: gettext("Promo code %{subject} revoked", b)

  defp text("client.created", b), do: gettext("Client %{subject} added", b)
  defp text("client.updated", b), do: gettext("Client %{subject} edited", b)
  defp text("client.deleted", b), do: gettext("Client %{subject} deleted", b)

  defp text("staff.created", b), do: gettext("Employee %{subject} added", b)
  defp text("staff.updated", b), do: gettext("Employee %{subject} edited", b)
  defp text("staff.password_changed", b), do: gettext("Password of %{subject} changed", b)
  defp text("staff.deleted", b), do: gettext("Employee %{subject} deleted", b)
  defp text("staff.logged_in", _b), do: gettext("Signed in")
  defp text("staff.logged_out", _b), do: gettext("Signed out")

  defp text("role.created", b), do: gettext("Role «%{subject}» created", b)
  defp text("role.updated", b), do: gettext("Role «%{subject}» edited", b)
  defp text("role.deleted", b), do: gettext("Role «%{subject}» deleted", b)

  defp text("branch.created", b), do: gettext("Branch «%{subject}» created", b)
  defp text("branch.updated", b), do: gettext("Branch «%{subject}» edited", b)
  defp text("branch.deleted", b), do: gettext("Branch «%{subject}» deleted", b)

  defp text(action, b), do: gettext("%{action}: %{subject}", Map.put(b, :action, action))

  defp subject(event), do: event.subject_label || "—"

  defp with_reason(text, nil), do: text

  defp with_reason(text, reason),
    do: gettext("%{text}, reason: %{reason}", text: text, reason: format_value(reason))

  defp format_value(value) when is_map(value) or is_list(value), do: Jason.encode!(value)
  defp format_value(value), do: value

  defp changes(metadata) do
    Enum.map_join(metadata, ", ", fn
      {"status", value} ->
        gettext("status → %{value}", value: OrderHelpers.status_label(value))

      {"payment_method", value} ->
        gettext("payment → %{value}", value: OrderHelpers.payment_label(value))

      {key, value} ->
        "#{key} → #{format_value(value)}"
    end)
  end
end
