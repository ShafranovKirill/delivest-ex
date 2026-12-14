defmodule Delivest.Promo.Codes do
  import Ecto.Query, warn: false

  alias Delivest.Promo.{Context, Eligibility, PromoCode, Promotion, Usage}
  alias Delivest.Repo

  @alphabet ~c"ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
  @length 8
  @attempts 5

  def find(nil, _code), do: nil
  def find(_branch_id, nil), do: nil

  def find(branch_id, code) do
    code = PromoCode.normalize(code)

    Repo.one(
      from(c in PromoCode,
        join: p in Promotion,
        on: p.id == c.promotion_id,
        where: c.branch_id == ^branch_id and fragment("upper(?)", c.code) == ^code,
        where: is_nil(p.deleted_at)
      )
    )
  end

  def checkout_options(branch_id, client_id) do
    if Delivest.Features.enabled?("promotions", {:branch, branch_id}) do
      owner =
        if client_id,
          do: dynamic([c], is_nil(c.client_id) or c.client_id == ^client_id),
          else: dynamic([c], is_nil(c.client_id))

      codes =
        Repo.all(
          from c in PromoCode,
            join: p in assoc(c, :promotion),
            where:
              c.branch_id == ^branch_id and p.branch_id == ^branch_id and p.enabled and
                is_nil(p.deleted_at),
            where: p.kind in [:public_code, :personal_code],
            where: ^owner,
            order_by: [desc: p.priority, asc: p.name, asc: c.code],
            preload: [promotion: p]
        )

      context = Context.new(branch_id: branch_id, client_id: client_id, source: "staff")
      usage = Usage.load_limited(Enum.map(codes, & &1.promotion), client_id, codes, nil)

      for code <- codes,
          Eligibility.check(code.promotion, code, context, usage) == :ok,
          do: {"#{code.code} — #{code.promotion.name}", code.code}
    else
      []
    end
  end

  def public_code(%Promotion{id: nil}), do: nil

  def public_code(%Promotion{id: id}) do
    Repo.one(from(c in PromoCode, where: c.promotion_id == ^id and is_nil(c.client_id), limit: 1))
  end

  def list_issued(%Promotion{id: id}) do
    from(c in PromoCode,
      where: c.promotion_id == ^id and not is_nil(c.client_id),
      order_by: [desc: c.inserted_at],
      preload: [:client]
    )
    |> Repo.all()
  end

  def list_for_client(client_id, branch_id) do
    from(c in PromoCode,
      join: p in Promotion,
      on: p.id == c.promotion_id,
      where: c.client_id == ^client_id and c.branch_id == ^branch_id and is_nil(p.deleted_at),
      order_by: [desc: c.inserted_at],
      preload: [promotion: p]
    )
    |> Repo.all()
  end

  def insert_unique(build_changeset, attempts \\ @attempts)

  def insert_unique(build_changeset, attempts) when attempts > 0 do
    case build_changeset.(generate()) |> Repo.insert() do
      {:ok, code} ->
        {:ok, code}

      {:error, %Ecto.Changeset{errors: [code: _]} = changeset} ->
        if attempts > 1,
          do: insert_unique(build_changeset, attempts - 1),
          else: {:error, changeset}

      error ->
        error
    end
  end

  def generate do
    @length
    |> :crypto.strong_rand_bytes()
    |> :binary.bin_to_list()
    |> Enum.map(&Enum.at(@alphabet, rem(&1, length(@alphabet))))
    |> List.to_string()
  end
end
