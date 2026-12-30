defmodule Delivest.SiteSnapshot.LinkAudit do
  @moduledoc """
  Read-only counts of saved direct storage URLs and unavailable referenced objects.
  The result contains no identifiers, URLs, object keys or personal data.
  """

  alias Delivest.{Franchise, Identity, Media, Net}
  alias Delivest.SiteSnapshot.{Assets, Fields, Storage}

  @types [
    :media_file,
    :product,
    :stock,
    :modifier,
    :tag,
    :franchise,
    :branch_info,
    :legal_document
  ]

  def run do
    files = Media.snapshot_audit_files()
    media = Map.new(files, &{&1.id, &1})
    catalog = Net.snapshot_audit_records()
    franchise = Franchise.snapshot_audit_records()
    result = Map.new(@types, &{&1, %{direct: 0, unavailable: 0}})

    {result, %{}}
    |> count(:media_file, files, fn file -> [{file.bucket, file.key}] end)
    |> count(:product, catalog.product, fn product -> media_ref(media, product.media_id) end)
    |> count(:stock, catalog.stock, fn stock -> media_ref(media, stock.media_id) end)
    |> count(:modifier, catalog.modifier, fn modifier -> public_ref(modifier.photo_key) end)
    |> count(:tag, catalog.tag, fn tag -> public_ref(tag.icon_key) end)
    |> count(:franchise, franchise.franchise, fn settings ->
      settings
      |> Fields.fields(Fields.image_fields())
      |> then(&Assets.expand(&1, [], []))
      |> Enum.map(&{Media.public_bucket(), &1})
    end)
    |> count(:branch_info, Identity.snapshot_audit_branch_info(), fn _ -> [] end)
    |> count(:legal_document, franchise.legal_document, fn _ -> [] end)
    |> elem(0)
  end

  defp count(state, type, records, references) do
    Enum.reduce(records, state, fn record, {report, cache} ->
      urls = record |> Map.from_struct() |> direct_urls()

      refs =
        (references.(record) ++ Enum.map(urls, &storage_ref/1))
        |> Enum.uniq()

      {unavailable, cache} =
        Enum.reduce(refs, {0, cache}, fn
          :missing, {count, seen} ->
            {count + 1, seen}

          {bucket, key} = ref, {count, seen} ->
            {available, seen} =
              case Map.fetch(seen, ref) do
                {:ok, available} ->
                  {available, seen}

                :error ->
                  available = Storage.exists?(bucket, key)
                  {available, Map.put(seen, ref, available)}
              end

            {count + if(available, do: 0, else: 1), seen}
        end)

      direct = length(urls)

      {Map.update!(report, type, fn counts ->
         %{direct: counts.direct + direct, unavailable: counts.unavailable + unavailable}
       end), cache}
    end)
  end

  defp media_ref(_media, nil), do: []

  defp media_ref(media, id) do
    case Map.get(media, id) do
      nil -> [:missing]
      file -> [{file.bucket, file.key}]
    end
  end

  defp public_ref(nil), do: []
  defp public_ref(key), do: [{Media.public_bucket(), key}]

  defp direct_urls(value) when is_map(value),
    do: value |> Map.values() |> Enum.flat_map(&direct_urls/1) |> Enum.uniq()

  defp direct_urls(value) when is_list(value),
    do: value |> Enum.flat_map(&direct_urls/1) |> Enum.uniq()

  defp direct_urls(value) when is_binary(value) do
    Regex.scan(~r{https?://[^\s<>"']+}, value)
    |> List.flatten()
    |> Enum.filter(&storage_url?/1)
    |> Enum.uniq()
  end

  defp direct_urls(_), do: []

  defp storage_url?(url) do
    uri = URI.parse(url)
    config = Application.get_env(:delivest, Delivest.Media, [])
    internal = ExAws.Config.new(:s3)
    hosts = [config[:public_host], internal.host] |> Enum.reject(&is_nil/1)

    uri.host in hosts and is_binary(uri.path) and
      Enum.any?([Media.public_bucket(), Media.private_bucket()], fn bucket ->
        String.starts_with?(uri.path, "/#{bucket}/")
      end)
  end

  defp storage_ref(url) do
    [bucket, key] =
      url
      |> URI.parse()
      |> Map.fetch!(:path)
      |> String.trim_leading("/")
      |> String.split("/", parts: 2)

    {bucket, key}
  end
end
