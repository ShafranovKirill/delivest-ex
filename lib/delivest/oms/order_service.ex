defmodule Delivest.Checkout.Creation do
  alias Delivest.Identity
  alias Delivest.Integrations.Crm
  alias Delivest.Checkout.Transaction

  def create_order(attrs, opts \\ []) do
    opts = Keyword.put_new(opts, :source, "app")

    with {:ok, branch} <- fetch_branch(attrs) do
      case Crm.provider_for(branch, opts[:source]) do
        nil ->
          Transaction.run(attrs, auto_accept_staff_order(opts))

        provider ->
          {prepared_attrs, crm} = Crm.prepare_order(attrs, provider)
          Transaction.run(prepared_attrs, Keyword.put(opts, :crm, crm))
      end
    end
  end

  defp auto_accept_staff_order(opts) do
    if opts[:auto_accept] == true and opts[:source] == "staff" do
      Keyword.put(opts, :advance, {:accepted, :system})
    else
      opts
    end
  end

  defp fetch_branch(attrs) do
    case Map.get(attrs, "branch_id") || Map.get(attrs, :branch_id) do
      nil ->
        {:error, :branch_id_required}

      branch_id ->
        case Identity.get_branch(branch_id, preload: [:info]) do
          {:ok, %Identity.Branch{} = branch} -> {:ok, branch}
          _ -> {:error, :branch_not_found}
        end
    end
  end
end
