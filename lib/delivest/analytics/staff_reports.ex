defmodule Delivest.Analytics.StaffReports do
  @moduledoc "Fresh staff access gate for statistics presentation queries."

  alias Delivest.Analytics.Reports
  alias Delivest.Identity

  @filter_keys ~w(channel link_id link_search branch_ids branch_id page)

  def read(actor, branch, period, tab, filters) do
    scope = scope(branch, tab)
    filters = Map.take(filters, @filter_keys)

    with :ok <- authorize(actor, scope),
         {:ok, report} <- Reports.read(actor, scope, period, tab, filters),
         :ok <- authorize(actor, scope) do
      {:ok, report}
    end
  end

  defp scope(_branch, "franchise"), do: :franchise
  defp scope(%{id: id}, _tab), do: {:branch, id}
  defp scope(nil, _tab), do: :network
  defp scope(_, _tab), do: :invalid

  defp authorize(actor, {:branch, branch_id}),
    do: Identity.authorize_fresh(actor, "statistics.read", branch_id)

  defp authorize(actor, scope) when scope in [:network, :franchise] do
    case Identity.fresh_staff(actor) do
      nil -> {:error, :forbidden}
      staff -> if Identity.can_view_franchise?(staff), do: :ok, else: {:error, :forbidden}
    end
  end

  defp authorize(_, _), do: {:error, :forbidden}
end
