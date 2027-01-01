defmodule Delivest.Popular.Read.Selection do
  @moduledoc "Read-only display fields, independent of editor commands and branch associations."
  use Ecto.Schema
  import Ecto.Query
  alias Delivest.{Relations, Repo}

  @primary_key false
  schema "popular_settings" do
    field :branch_id, :binary_id
    field :mode, Ecto.Enum, values: [:off, :auto, :manual], default: :off
    field :show_in_menu, :boolean, default: false
    field :show_in_cart, :boolean, default: true
    field :auto_product_ids, {:array, :binary_id}, default: []
  end

  def get_settings(branch_id),
    do: Repo.get_by(__MODULE__, branch_id: branch_id) || %__MODULE__{branch_id: branch_id}

  def list_product_ids(branch_id) do
    branch_id
    |> ordered_entries()
    |> select([e], e.product_id)
    |> Repo.all()
  end

  def list_product_ids(branch_id, ids) do
    branch_id
    |> ordered_entries()
    |> where([e], e.product_id in ^ids)
    |> select([e], e.product_id)
    |> Repo.all()
  end

  def ordered_entries(branch_id) do
    from(e in subquery(Relations.link_query(:popular_products)),
      where: e.branch_id == ^branch_id,
      order_by: [asc: e.position, asc: e.inserted_at, asc: e.id]
    )
  end
end
