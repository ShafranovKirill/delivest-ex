defmodule Delivest.Net.ProductEditor.Snapshot do
  @moduledoc "Editable state shown to the actor when the product was opened."
  @enforce_keys [:product, :branch_id, :modifier_group_ids, :combo_groups]
  defstruct @enforce_keys
end
