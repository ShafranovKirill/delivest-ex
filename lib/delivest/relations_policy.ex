defmodule Delivest.RelationsPolicy do
  @moduledoc "Trusted catalog policy adapter used inside ownership transactions."

  @callback stock_product(module(), map(), Ecto.UUID.t()) :: Ecto.UUID.t() | nil
  @callback lock_stock_product(module(), Ecto.UUID.t() | nil) :: :ok | {:error, :forbidden}
  @callback lock_branches(module(), [Ecto.UUID.t()], boolean()) :: :ok | {:error, :forbidden}
  @callback available?(module(), map(), Ecto.UUID.t() | nil, [Ecto.UUID.t()], atom(), term()) ::
              boolean()
  @callback authorize(module(), term(), map(), [Ecto.UUID.t()], Ecto.UUID.t(), term()) ::
              :ok | {:error, :forbidden}
end
