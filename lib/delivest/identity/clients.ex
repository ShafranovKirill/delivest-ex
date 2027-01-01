defmodule Delivest.Identity.Clients do
  import Ecto.Query
  alias Delivest.Repo
  alias Delivest.Identity.{Access, Client, Staff}
  alias Delivest.Audit

  @spec list_clients(map(), map()) ::
          {:ok, {[Client.t()], Flop.Meta.t()}} | {:error, Flop.Meta.t()} | {:error, :forbidden}
  def list_clients(staff, params \\ %{}) do
    if allowed?(staff, "clients.read") do
      query = where(Client, [c], is_nil(c.deleted_at))

      Flop.validate_and_run(query, params, for: Client)
    else
      {:error, :forbidden}
    end
  end

  @spec get_client(map(), String.t()) ::
          {:ok, Client.t()} | {:error, :not_found} | {:error, :forbidden}
  def get_client(staff, id) do
    if allowed?(staff, "clients.read") do
      case Ecto.UUID.cast(id) do
        {:ok, id} ->
          Client
          |> where([c], is_nil(c.deleted_at))
          |> Repo.get(id)
          |> case do
            nil -> {:error, :not_found}
            client -> {:ok, client}
          end

        :error ->
          {:error, :not_found}
      end
    else
      {:error, :forbidden}
    end
  end

  @spec get_or_create_client_by_phone(String.t(), map()) ::
          {:ok, Client.t()} | {:error, Ecto.Changeset.t()}
  def get_or_create_client_by_phone(phone, attrs \\ %{}) do
    case get_active_client_by_phone(phone) do
      %Client{} = client ->
        update_client_if_changed(client, attrs)

      nil ->
        create_client(Map.put(attrs, :phone, phone))
    end
  end

  @spec create_client(map(), term()) ::
          {:ok, Client.t()} | {:error, Ecto.Changeset.t()} | {:error, :forbidden}
  def create_client(attrs, actor \\ :system) do
    if actor == :system or allowed?(actor, "clients.create") do
      %Client{}
      |> Client.changeset(attrs)
      |> Repo.insert()
      |> Audit.track(actor, "client.created")
    else
      {:error, :forbidden}
    end
  end

  @spec update_client(map(), Client.t(), map()) ::
          {:ok, Client.t()} | {:error, Ecto.Changeset.t()} | {:error, :forbidden}
  def update_client(staff, %Client{} = client, attrs) do
    staff
    |> do_update_client(client, attrs)
    |> Audit.track(staff, "client.updated")
  end

  defp do_update_client(staff, %Client{} = client, attrs) do
    with_locked_client(staff, client, "clients.update", fn current ->
      current |> Client.changeset(attrs) |> Repo.update()
    end)
  end

  @spec soft_delete_client(map(), Client.t()) ::
          {:ok, Client.t()} | {:error, Ecto.Changeset.t()} | {:error, :forbidden}
  def soft_delete_client(staff, %Client{} = client) do
    staff
    |> do_soft_delete_client(client)
    |> Audit.track(staff, "client.deleted")
  end

  defp do_soft_delete_client(staff, %Client{} = client) do
    with_locked_client(staff, client, "clients.delete", fn current ->
      current
      |> Ecto.Changeset.change(%{deleted_at: DateTime.utc_now(:second)})
      |> Repo.update()
    end)
  end

  @spec get_clients_map([String.t()]) :: %{String.t() => Client.t()}
  def get_clients_map(ids) when is_list(ids) do
    Client
    |> where([c], c.id in ^ids)
    |> where([c], is_nil(c.deleted_at))
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  @spec search_clients(map(), String.t(), integer()) :: [Client.t()] | {:error, :forbidden}
  def search_clients(staff, query, limit \\ 10) do
    if allowed?(staff, "clients.read") do
      search_term = "%#{query}%"

      Client
      |> where([c], is_nil(c.deleted_at))
      |> where([c], ilike(c.name, ^search_term) or ilike(c.phone, ^search_term))
      |> limit(^limit)
      |> Repo.all()
    else
      {:error, :forbidden}
    end
  end

  @spec get_client_ids_by_search(String.t()) :: [String.t()]
  def get_client_ids_by_search(query) do
    search_term = "%#{query}%"

    Client
    |> where([c], is_nil(c.deleted_at))
    |> where([c], ilike(c.name, ^search_term) or ilike(c.phone, ^search_term))
    |> select([c], c.id)
    |> Repo.all()
  end

  def client_blocked?(nil), do: false

  def client_blocked?(client_id),
    do: Repo.exists?(from(c in Client, where: c.id == ^client_id and c.status == :blocked))

  def resolve_client(attrs, opts \\ []) do
    client_id = attrs["client_id"]
    phone = attrs["customer_phone"]
    name = attrs["customer_name"]

    cond do
      present?(client_id) ->
        {:ok, client_id}

      present?(phone) ->
        case find_or_create_client(phone, %{name: name}, opts) do
          {:ok, %Client{id: id}} -> {:ok, id}
          {:error, changeset} -> {:error, changeset}
        end

      true ->
        {:ok, nil}
    end
  end

  @spec fetch_or_create_by_phone(String.t(), map()) ::
          {:ok, Client.t()} | {:error, Ecto.Changeset.t()}
  def fetch_or_create_by_phone(phone, attrs \\ %{}) do
    case get_active_client_by_phone(phone) do
      %Client{} = client -> {:ok, client}
      nil -> create_client(Map.put(attrs, :phone, phone))
    end
  end

  @spec get_active_client(String.t()) :: Client.t() | nil
  def get_active_client(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Client |> where([c], is_nil(c.deleted_at)) |> Repo.get(id)
      :error -> nil
    end
  end

  defp find_or_create_client(phone, attrs, opts) do
    if Keyword.get(opts, :update_existing, true),
      do: get_or_create_client_by_phone(phone, attrs),
      else: fetch_or_create_by_phone(phone, attrs)
  end

  defp present?(nil), do: false
  defp present?(val) when is_binary(val), do: String.trim(val) != ""
  defp present?(_), do: false

  def get_active_client_by_phone(phone) do
    Client
    |> where([c], c.phone == ^phone)
    |> where([c], is_nil(c.deleted_at))
    |> limit(1)
    |> Repo.one()
  end

  defp update_client_if_changed(%Client{} = client, attrs) do
    sanitized_attrs = Map.take(attrs, [:name, "name"])

    client
    |> Client.changeset(sanitized_attrs)
    |> Repo.update()
  end

  defp allowed?(%Staff{} = staff, permission) do
    staff |> Access.fresh_staff() |> Access.can?(permission)
  end

  defp allowed?(_, _permission), do: false

  defp with_locked_client(staff, %Client{id: id}, permission, update) do
    with true <- allowed?(staff, permission),
         {:ok, id} <- Ecto.UUID.cast(id) do
      Repo.transaction(fn ->
        current =
          Repo.one(
            from c in Client,
              where: c.id == ^id and is_nil(c.deleted_at),
              lock: "FOR UPDATE"
          )

        if is_nil(current) or not allowed?(staff, permission),
          do: Repo.rollback(:forbidden)

        case update.(current) do
          {:ok, updated} -> updated
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    else
      _ -> {:error, :forbidden}
    end
  end
end
