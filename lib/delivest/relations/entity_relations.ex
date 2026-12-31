defmodule Delivest.Relations.EntityRelations do
  @moduledoc "Compatibility entry points for trusted internal maintenance."
  alias Delivest.Relations.{Context, EntityRelation, Ownership}
  alias Delivest.Repo
  alias Ecto.Changeset

  def create_relation(repo, from_type, from_id, to_type, to_id),
    do: attach(repo, from_type, from_id, to_type, to_id, {:attach, :preserve})

  def create_relation(repo, from_type, from_id, to_type, to_id, payload),
    do: attach(repo, from_type, from_id, to_type, to_id, {:attach, {:replace, payload}})

  defp attach(repo, from_type, from_id, to_type, to_id, action) do
    changeset = changeset(from_type, from_id, to_type, to_id, action)

    with {:ok, _} <- Changeset.apply_action(changeset, :insert),
         {:ok, key} <- key(from_type, to_type) do
      case Ownership.command(Context.maintenance(repo), %{
             key: key,
             from: from_id,
             to: to_id,
             action: action
           }) do
        {:ok, %EntityRelation{} = row} ->
          {:ok, row}

        {:error, %Changeset{} = failed} ->
          {:error, failed}

        {:error, reason} ->
          Changeset.apply_action(
            Changeset.add_error(changeset, :to_id, "relation rejected: #{inspect(reason)}"),
            :insert
          )
      end
    else
      {:error, %Changeset{}} = error ->
        error

      _ ->
        Changeset.apply_action(
          Changeset.add_error(changeset, :to_entity_type, "unsupported relation"),
          :insert
        )
    end
  end

  def delete_relation(from_type, from_id, to_type, to_id),
    do: delete_relation(Repo, from_type, from_id, to_type, to_id)

  def delete_relation(repo, from_type, from_id, to_type, to_id) do
    with {:ok, key} <- key(from_type, to_type),
         {:ok, result} <-
           Ownership.command(Context.maintenance(repo), %{
             key: key,
             from: from_id,
             to: to_id,
             action: :detach
           }) do
      result
    else
      _ -> {0, nil}
    end
  end

  defp changeset(from_type, from_id, to_type, to_id, action) do
    payload =
      case action do
        {:attach, {:replace, object}} -> object
        _ -> %{}
      end

    EntityRelation.changeset(%EntityRelation{}, %{
      from_entity_type: from_type,
      from_id: from_id,
      to_entity_type: to_type,
      to_id: to_id,
      payload: payload
    })
  end

  defp key("Branch", to_type) do
    case Ownership.pair(to_type) do
      nil -> :error
      pair -> {:ok, pair.forward}
    end
  end

  defp key(_, _), do: :error
end
