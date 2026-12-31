defmodule Delivest.Relations.EntityRelation do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "entity_relations" do
    field :from_entity_type, :string
    field :from_id, :binary_id
    field :to_entity_type, :string
    field :to_id, :binary_id
    field :payload, :map, default: %{}

    timestamps()
  end

  # Relix accepts only textual UUIDs and folds mixed case to canonical form.
  def uuid(id) when is_binary(id) do
    case Relix.Relations.reference(Delivest.Relations.Directory, :branch, {:branch, id}) do
      {:ok, {:branch, canonical}} -> {:ok, canonical}
      _ -> :error
    end
  end

  def uuid(_), do: :error

  def changeset(entity_relation, attrs) do
    entity_relation
    |> cast(attrs, [:from_entity_type, :from_id, :to_entity_type, :to_id, :payload],
      empty_values: []
    )
    |> validate_required([:from_entity_type, :from_id, :to_entity_type, :to_id, :payload])
    |> validate_uuid(:from_id)
    |> validate_uuid(:to_id)
    |> validate_pair()
    |> validate_change(:payload, fn :payload, value ->
      if is_map(value) and json?(value), do: [], else: [payload: "must be a JSON object"]
    end)
    |> unique_constraint([:from_entity_type, :from_id, :to_entity_type, :to_id],
      name: :entity_relations_unique_index
    )
  end

  defp validate_uuid(changeset, key) do
    case uuid(get_field(changeset, key)) do
      {:ok, id} -> put_change(changeset, key, id)
      :error -> add_error(changeset, key, "is invalid")
    end
  end

  defp validate_pair(changeset) do
    from = get_field(changeset, :from_entity_type)
    to = get_field(changeset, :to_entity_type)

    case Delivest.Relations.Registry.fetch(from, to) do
      {:ok, _} ->
        changeset

      :error ->
        if Delivest.Relations.Links.allowed_pair?(from, to),
          do: changeset,
          else: add_error(changeset, :to_entity_type, "unsupported relation")
    end
  end

  defp json?(value) when is_map(value) and not is_struct(value) do
    Enum.all?(value, fn {key, item} -> is_binary(key) and json?(key) and json?(item) end)
  end

  defp json?(value) when is_binary(value),
    do: String.valid?(value) and not String.contains?(value, <<0>>)

  defp json?([]), do: true
  defp json?([head | tail]) when is_list(tail), do: json?(head) and json?(tail)
  defp json?(value), do: is_number(value) or is_boolean(value) or is_nil(value)
end
