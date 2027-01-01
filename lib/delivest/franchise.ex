defmodule Delivest.Franchise do
  @doc "Read-only franchise records for snapshot storage auditing."
  def snapshot_audit_records do
    %{
      franchise: Delivest.Repo.all(Delivest.Franchise.Settings),
      legal_document: Delivest.Repo.all(Delivest.Franchise.LegalDocument)
    }
  end

  alias Delivest.Identity
  alias Delivest.Franchise.{Assets, Documents, SettingsStore, Templates}
  alias Delivest.Franchise.Rating

  defdelegate get_settings, to: SettingsStore, as: :get
  defdelegate change_settings(settings, attrs \\ %{}), to: SettingsStore, as: :change
  defdelegate list_documents, to: Documents, as: :list
  defdelegate parse_document_kind(value), to: Documents, as: :parse_kind
  defdelegate placeholders, to: Templates
  defdelegate icon_url(settings, name), to: Assets
  defdelegate share_image_url(settings), to: Assets
  defdelegate logo_url(settings), to: Assets
  defdelegate logo_dark_url(settings), to: Assets
  defdelegate snapshot_put_settings(attrs, images), to: SettingsStore, as: :snapshot_put

  def snapshot_put_document(kind, body) do
    if not Delivest.Repo.in_transaction?(),
      do: raise(ArgumentError, "snapshot document requires a transaction")

    Documents.save(kind, body)
  end

  @logo_fields %{light: :logo_key, dark: :logo_dark_key}

  def update_settings(staff, attrs) do
    authorized(staff, fn ->
      case SettingsStore.save_with_previous(attrs) do
        {:ok, {before, after_save}} ->
          if before.maintenance_enabled != after_save.maintenance_enabled do
            Delivest.Audit.record(staff, "storefront.maintenance_changed", :franchise,
              metadata: %{
                "scope" => "franchise",
                "enabled" => after_save.maintenance_enabled
              }
            )
          end

          {:ok, after_save}

        error ->
          error
      end
    end)
  end

  def update_yandex_rating(staff, attrs), do: Rating.store_manual(staff, attrs)

  def update_icon(staff, binary),
    do: authorized(staff, fn -> replace_image(:icon_key, Assets.store_icon(binary)) end)

  def remove_icon(staff), do: authorized(staff, fn -> replace_image(:icon_key, {:ok, nil}) end)

  def update_share_image(staff, binary),
    do:
      authorized(staff, fn ->
        replace_image(:share_image_key, Assets.store_share_image(binary))
      end)

  def remove_share_image(staff),
    do: authorized(staff, fn -> replace_image(:share_image_key, {:ok, nil}) end)

  def update_logo(staff, variant, binary),
    do: authorized(staff, fn -> replace_image(logo_field(variant), Assets.store_logo(binary)) end)

  def remove_logo(staff, variant),
    do: authorized(staff, fn -> replace_image(logo_field(variant), {:ok, nil}) end)

  def update_document(staff, kind, body),
    do: authorized(staff, fn -> Documents.save(kind, body) end)

  def reset_document(staff, kind), do: authorized(staff, fn -> Documents.reset(kind) end)

  def get_document(kind) do
    document = Documents.get(kind)
    %{document | body: Templates.render(document.body, get_settings())}
  end

  defp replace_image(field, {:ok, value}) do
    previous = SettingsStore.current(field)

    with {:ok, settings} <- SettingsStore.save_images(%{field => value}) do
      if previous != value, do: delete_image(field, previous)
      {:ok, settings}
    end
  end

  defp replace_image(_field, error), do: error

  defp delete_image(:icon_key, dir), do: Assets.delete_icon(dir)
  defp delete_image(:share_image_key, key), do: Assets.delete_share_image(key)
  defp delete_image(_logo_field, key), do: Assets.delete_logo(key)

  defp logo_field(variant), do: Map.fetch!(@logo_fields, variant)

  defp authorized(staff, fun) do
    if Identity.can?(staff, "franchise.update"), do: fun.(), else: {:error, :forbidden}
  end
end
