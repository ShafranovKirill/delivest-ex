defmodule Delivest.Relations.Ownership do
  @moduledoc "The single declaration of catalog ownership pairs."
  @behaviour Relix.Relations.Provider

  @pairs [
    %{
      type: :product,
      table: "products",
      forward: :branch_products,
      reverse: :product_owners,
      target_delete: :keep_on_soft_delete,
      effects: [:menu, :dependent_stories]
    },
    %{
      type: :category,
      table: "categories",
      forward: :branch_categories,
      reverse: :category_owners,
      target_delete: :detach_on_delete,
      effects: [:menu]
    },
    %{
      type: :stock,
      table: "stocks",
      forward: :branch_stocks,
      reverse: :stock_owners,
      target_delete: :detach_on_delete,
      effects: [:stories]
    }
  ]

  def pairs, do: @pairs

  @impl true
  def definitions do
    read = %{
      consumer: :service,
      limits: :internal,
      archive: :retained,
      denial_test: "test/delivest/relations_directory_test.exs",
      budget: 1
    }

    write = %{
      consumer: :editor,
      limits: :internal,
      archive: :active,
      denial_test: "test/delivest/relations_directory_test.exs",
      authority: :edit_all,
      effects: [:menu]
    }

    questions =
      Enum.flat_map(@pairs, fn pair ->
        base = %{
          version: 1,
          scope: :installation,
          policy: :service,
          cardinality: :many_to_many,
          identity: :target,
          sources: [:direct],
          lifecycle: :retained,
          ordering: [{:target_id, :asc, :last}],
          definition: "lib/delivest/relations/ownership.ex"
        }

        fact = %{
          identity: :typed_pair,
          metadata: :json_object,
          from_policy: :edit_all,
          to_policy: :edit_all
        }

        [
          Map.merge(base, %{
            key: pair.forward,
            inverse: pair.reverse,
            from: :branch,
            to: pair.type,
            fact: fact,
            operations: %{
              grouped: read,
              union: read,
              exists: read,
              attach: %{write | effects: pair.effects},
              detach: %{write | archive: :maintenance, effects: pair.effects}
            }
          }),
          Map.merge(base, %{
            key: pair.reverse,
            inverse: pair.forward,
            from: pair.type,
            to: :branch,
            operations: %{grouped: read, exists: read}
          })
        ]
      end)

    %{
      types: %{branch: :uuid, product: :uuid, category: :uuid, stock: :uuid},
      scopes: [:installation],
      policies: [:service, :edit_all],
      lifecycles: [:retained, :active, :maintenance],
      projections: %{},
      filters: %{},
      questions: questions,
      limits: %{
        internal: %{
          string_bytes: 4096,
          token_bytes: 64,
          page_default: 20,
          page_max: 100,
          sources_max: 256,
          group_default: 20,
          group_max: 20,
          items_max: 4096
        }
      }
    }
  end

  @impl true
  def read(_context, _input), do: {:error, :forbidden}
  @impl true
  def load_set(_context, _input), do: {:error, :forbidden}
  @impl true
  def command(_context, _input), do: {:error, :forbidden}
end
