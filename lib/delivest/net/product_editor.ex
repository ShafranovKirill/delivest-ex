defmodule Delivest.Net.ProductEditor do
  @moduledoc "Creates or edits a product and its groups in one catalog transaction."

  import Ecto.Changeset, only: [add_error: 3, apply_action: 2, apply_changes: 1]

  alias Delivest.{Audit, Gateway, Identity, Repo}
  alias Delivest.Identity.Branch
  alias Delivest.Integrations.Crm
  alias Delivest.Net.{Catalogs, Combos, Modifiers, Product, ProductCrmIds, Products}
  alias Delivest.Net.ProductEditor.Snapshot
  alias Delivest.Net.SharedOwnership

  @editable_fields ~w(name old_price price description quantity weight measure_unit calories proteins fats carbohydrates excise is_active is_combo category_id media_id slug tags stars_price stars_reward suggested)a
  @form_fields @editable_fields ++ [:crm_ids]
  @field_params Enum.map(@form_fields, &Atom.to_string/1)

  def snapshot(%Product{} = product, branch_id) do
    product = product |> Repo.preload(:external_ids) |> ProductCrmIds.load(branch_id)

    %Snapshot{
      product: SharedOwnership.snapshot(product),
      branch_id: branch_id,
      modifier_group_ids: Modifiers.group_ids(product.id),
      combo_groups: if(product.is_combo, do: Combos.load(product.id), else: [])
    }
  end

  def change(nil, attrs), do: Product.changeset(%Product{is_active: false}, form_attrs(attrs))

  def change(%Snapshot{product: product}, attrs),
    do: Product.changeset(product, form_attrs(attrs))

  @doc "Pass a snapshot for an edit or nil for a new product."
  def save(staff, branch_id, snapshot, %{
        attrs: attrs,
        modifier_group_ids: group_ids,
        combo_groups: combos
      }) do
    changeset = change(snapshot, attrs)
    action = if snapshot, do: :update, else: :insert

    with {:ok, _} <- apply_action(changeset, action) do
      Repo.transaction(fn ->
        if action == :insert or Map.has_key?(changeset.changes, :tags),
          do: Catalogs.lock_tag_membership(:assign)

        result =
          if snapshot do
            update(staff, branch_id, snapshot, changeset, group_ids, combos)
          else
            create(staff, branch_id, changeset, group_ids, combos)
          end

        case result do
          {:ok, product, branch_ids, actor} ->
            case record(actor, action, product, branch_id) do
              {:ok, event} -> {product, branch_ids, event}
              {:error, reason} -> Repo.rollback(reason)
            end

          {:error, reason} ->
            Repo.rollback(form_error(reason, %{changeset | action: action}))
        end
      end)
      |> publish(action, branch_id)
    end
  end

  defp update(
         staff,
         branch_id,
         %Snapshot{branch_id: branch_id} = snapshot,
         changeset,
         group_ids,
         combos
       ) do
    current = Products.lock_product(snapshot.product.id)
    staff = Identity.fresh_staff(staff)
    attrs = Map.take(changeset.changes, @form_fields)

    with :ok <- Identity.authorize(staff, "products.update", branch_id),
         true <- current != nil,
         :ok <- compare_snapshot(snapshot, current, branch_id),
         :ok <- crm_edit_permission(current, branch_id, attrs),
         {:ok, group_ids} <- prepare_groups(staff, current, branch_id, attrs, group_ids),
         {:ok, group_ids} <- lock_groups(group_ids, snapshot.modifier_group_ids),
         {:ok, combo_changed?} <- combo_changed?(current, branch_id, attrs, combos),
         {:ok, {saved, branch_ids}} <-
           Products.persist_update(staff, current, Map.put(attrs, :branch_id, branch_id),
             shared_change: group_ids != snapshot.modifier_group_ids or combo_changed?
           ),
         {:ok, _} <- attach_groups(staff, saved.id, group_ids, snapshot.modifier_group_ids),
         {:ok, _} <- save_combo(staff, saved, branch_id, combos) do
      {:ok, saved, branch_ids, staff}
    else
      stale when stale in [false, nil] -> {:error, :conflict}
      error -> error
    end
  end

  defp update(_staff, _branch_id, _snapshot, _changeset, _group_ids, _combos),
    do: {:error, :forbidden}

  defp combo_changed?(current, branch_id, attrs, combos) do
    if current.is_combo and not Map.has_key?(attrs, :is_combo) do
      Combos.changed?(current, branch_id, combos)
    else
      {:ok, false}
    end
  end

  defp create(staff, branch_id, changeset, group_ids, combos) do
    staff = Identity.fresh_staff(staff)
    attrs = changeset |> apply_changes() |> Map.take(@form_fields)

    with :ok <- Identity.authorize(staff, "products.create", branch_id),
         %Branch{} = branch <- Repo.get(Branch, branch_id),
         true <- is_nil(branch.deleted_at),
         false <- Gateway.crm?(Repo.preload(branch, :info), :menu),
         {:ok, group_ids} <- Modifiers.lock_groups(group_ids),
         {:ok, product} <- Products.persist_create(staff, branch_id, attrs),
         {:ok, _} <- attach_groups(staff, product.id, group_ids, []),
         {:ok, _} <- save_combo(staff, product, branch_id, combos) do
      {:ok, product, [branch_id], staff}
    else
      denied when denied in [true, false, nil] -> {:error, :forbidden}
      error -> error
    end
  end

  defp compare_snapshot(snapshot, current, branch_id) do
    owners = SharedOwnership.branches("Product", current.id)

    if branch_id in owners and snapshot.product.owner_snapshot == owners and
         same_product?(snapshot, current) and
         snapshot.modifier_group_ids == Modifiers.group_ids(current.id) and
         (not current.is_combo or snapshot.combo_groups == Combos.load(current.id)),
       do: :ok,
       else: {:error, :conflict}
  end

  defp same_product?(snapshot, current) do
    current = current |> Repo.preload(:external_ids) |> ProductCrmIds.load(snapshot.branch_id)
    Map.take(snapshot.product, @form_fields) == Map.take(current, @form_fields)
  end

  defp crm_edit_permission(current, branch_id, attrs) do
    if Crm.menu_owner(branch_id, current.id) &&
         Enum.any?([:name, :price, :weight], &Map.has_key?(attrs, &1)),
       do: {:error, :crm_owned},
       else: :ok
  end

  defp prepare_groups(staff, current, branch_id, %{is_combo: false}, _ids)
       when current.is_combo do
    with {:ok, _} <- Combos.clear(staff, current, branch_id), do: {:ok, []}
  end

  defp prepare_groups(_staff, _current, _branch_id, %{is_combo: true}, _ids), do: {:ok, []}
  defp prepare_groups(_staff, _current, _branch_id, _attrs, ids), do: {:ok, ids}

  defp lock_groups(group_ids, group_ids), do: {:ok, group_ids}
  defp lock_groups(group_ids, _original), do: Modifiers.lock_groups(group_ids)

  defp attach_groups(_staff, _id, group_ids, group_ids), do: {:ok, :unchanged}

  defp attach_groups(staff, id, group_ids, _original),
    do: Modifiers.attach(staff, id, group_ids, notify: false)

  defp save_combo(_staff, %Product{is_combo: false}, _branch_id, _groups), do: {:ok, :unchanged}

  defp save_combo(staff, product, branch_id, groups),
    do: Combos.replace(staff, product, branch_id, groups)

  defp form_error(:invalid_combo, changeset),
    do: add_error(changeset, :is_combo, "has invalid groups or options")

  defp form_error(:invalid_modifier_groups, changeset),
    do: add_error(changeset, :modifier_group_ids, "contain an unavailable group")

  defp form_error(reason, _changeset), do: reason

  defp form_attrs(attrs) when is_map(attrs) do
    attrs = Map.take(attrs, @form_fields ++ @field_params)

    case attrs do
      %{"tags" => tags} when is_list(tags) -> %{attrs | "tags" => Enum.reject(tags, &(&1 == ""))}
      _ -> attrs
    end
  end

  defp record(staff, :insert, product, branch_id),
    do: Audit.record(staff, "product.created", product, branch_id: branch_id, publish: false)

  defp record(staff, :update, product, _branch_id),
    do: Audit.record(staff, "product.updated", product, publish: false)

  defp publish({:ok, {product, _branch_ids, event}}, :insert, branch_id) do
    Products.publish_created(branch_id, product)
    unless Repo.in_transaction?(), do: Audit.publish(event)
    {:ok, product}
  end

  defp publish({:ok, {product, branch_ids, event}}, :update, _branch_id) do
    Products.publish_updated(branch_ids, product)
    unless Repo.in_transaction?(), do: Audit.publish(event)
    {:ok, product}
  end

  defp publish(error, _action, _branch_id), do: error
end
