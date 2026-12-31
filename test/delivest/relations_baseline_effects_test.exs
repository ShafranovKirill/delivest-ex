defmodule Delivest.RelationsBaselineEffectsTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.Relations

  test "attach, repeat and detach retain the source revision and publication effects" do
    branch = insert(:branch)
    product = insert(:product)
    Phoenix.PubSub.subscribe(Delivest.PubSub, "branch_products:#{branch.id}")

    before = revisions()

    assert {:ok, row} =
             Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)

    after_attach = revisions()
    assert delta(before, after_attach, "menu", branch.id) == 1
    assert delta(before, after_attach, "stories", "*") == 1
    attach_events = events()
    assert attach_events == []

    assert {:ok, repeated} =
             Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)

    assert repeated.id == row.id
    after_repeat = revisions()
    assert after_repeat == after_attach
    repeat_events = events()
    assert repeat_events == []

    assert {1, nil} =
             Relations.delete_relation(Repo, "Branch", branch.id, "Product", product.id)

    after_detach = revisions()
    assert delta(after_repeat, after_detach, "menu", branch.id) == 1
    assert delta(after_repeat, after_detach, "stories", "*") == 1
    detach_events = events()
    assert detach_events == []

    if path = System.get_env("RELIX_EFFECTS_PATH") do
      report = %{
        schema: 1,
        source: "direct_relation_product",
        revision_deltas: %{
          attach: revision_delta(before, after_attach, branch.id),
          repeat: revision_delta(after_attach, after_repeat, branch.id),
          detach: revision_delta(after_repeat, after_detach, branch.id)
        },
        pubsub_events: %{
          attach: attach_events,
          repeat: repeat_events,
          detach: detach_events
        }
      }

      File.mkdir_p!(Path.dirname(path))
      File.write!(path, Jason.encode!(report, pretty: true))
    end
  end

  defp revisions do
    Repo.query!("""
    SELECT section, scope, delta FROM storefront_revision_pending
    WHERE transaction_id = pg_current_xact_id() AND section IN ('menu', 'stories')
    """)
    |> Map.fetch!(:rows)
    |> Map.new(fn [section, scope, value] -> {{section, scope}, value} end)
  end

  defp delta(before, current, section, scope) do
    Map.get(current, {section, scope}, 0) - Map.get(before, {section, scope}, 0)
  end

  defp revision_delta(before, current, branch_id) do
    (Map.keys(before) ++ Map.keys(current))
    |> Enum.uniq()
    |> Enum.sort()
    |> Map.new(fn {section, scope} ->
      label = if scope == branch_id, do: "A", else: scope
      {"#{section}:#{label}", delta(before, current, section, scope)}
    end)
  end

  defp events, do: events([])

  defp events(acc) do
    receive do
      {kind, _} when kind in [:product_created, :product_updated, :product_deleted] ->
        events([Atom.to_string(kind) | acc])

      :catalog_changed ->
        events(["catalog_changed" | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
