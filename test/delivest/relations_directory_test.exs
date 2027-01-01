defmodule Delivest.RelationsDirectoryTest do
  use ExUnit.Case, async: true

  alias Delivest.Relations.{Directory, Ownership, Registry}

  test "the catalog declares exactly six directions and only forward writes" do
    assert :ok =
             Relix.Relations.Registry.check!(Directory, [
               Directory,
               Ownership,
               Delivest.Relations.Links
             ])

    assert Directory.__relix__(:providers) == [
             ownership: Ownership,
             links: Delivest.Relations.Links
           ]

    assert Directory.__relix__(:questions)
           |> Enum.filter(&(elem(&1.key, 0) == :ownership))
           |> Enum.map(& &1.key)
           |> Enum.sort() ==
             Enum.sort([
               {:ownership, :branch_products},
               {:ownership, :product_owners},
               {:ownership, :branch_categories},
               {:ownership, :category_owners},
               {:ownership, :branch_stocks},
               {:ownership, :stock_owners}
             ])

    assert {:error, :forbidden} = Ownership.read(%{}, %{})
    assert {:error, :forbidden} = Ownership.load_set(%{}, %{})
    assert {:error, :forbidden} = Ownership.command(%{}, %{})

    for pair <- Ownership.pairs() do
      {:ok, forward} = Relix.Relations.lookup(Directory, {:ownership, pair.forward})
      {:ok, reverse} = Relix.Relations.lookup(Directory, {:ownership, pair.reverse})
      assert forward.inverse == reverse.key
      assert reverse.inverse == forward.key
      assert forward.from == :branch
      assert forward.to == pair.type
      assert reverse.from == pair.type
      assert reverse.to == :branch
      assert forward.version == if(pair.type == :stock, do: 1, else: 2)
      assert reverse.version == forward.version

      expected_operations =
        [
          :attach,
          :detach,
          :exists,
          :grouped,
          :union
        ] ++ if(pair.type == :stock, do: [], else: [:search_set])

      assert Enum.sort(Map.keys(forward.operations)) == Enum.sort(expected_operations)

      assert Map.keys(reverse.operations) |> Enum.sort() == [:exists, :grouped]
      assert {:error, :unsupported_operation} = Relix.Relations.operation(reverse, :attach)
      assert {:error, :unsupported_operation} = Relix.Relations.operation(reverse, :detach)

      assert {:ok, %{notify: effects}} =
               Registry.fetch("Branch", pair.type |> Atom.to_string() |> String.capitalize())

      assert effects == pair.effects
      assert {:ok, _} = Registry.target_type(pair.table)
    end

    assert :error = Registry.fetch("Product", "Branch")
    assert :error = Registry.fetch("Branch", "Unknown")
  end

  test "unregistered operation and inventory drift fail" do
    {:ok, q} = Relix.Relations.lookup(Directory, {:ownership, :branch_products})
    assert {:error, :unsupported_operation} = Relix.Relations.operation(q, :page)

    assert_raise ArgumentError, fn ->
      Relix.Relations.Registry.check!(Directory, [Directory])
    end
  end
end
