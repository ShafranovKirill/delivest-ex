defmodule Delivest.Features do
  @moduledoc "Host-managed feature gates for one franchise and its branches."

  alias Delivest.Features.{Configuration, Gates}

  defdelegate enabled?(feature, scope), to: Gates
  defdelegate enabled_branches(feature, ids), to: Gates
  defdelegate enabled_branches_many(features, ids), to: Gates
  defdelegate snapshot(feature, scope), to: Gates
  defdelegate snapshots(features, scope), to: Gates
  defdelegate still_enabled?(feature, scope, generation), to: Gates
  defdelegate with_enabled(feature, scope, generation, fun), to: Gates
  defdelegate with_enabled_many(requests, fun), to: Gates
  defdelegate publish_if_enabled(requests, fun), to: Gates
  defdelegate disable_preview(feature, scope), to: Gates
  defdelegate scope_key(scope), to: Gates
  defdelegate parse_scope(key), to: Gates

  defdelegate configure(feature, scope, enabled, opts), to: Configuration
end
