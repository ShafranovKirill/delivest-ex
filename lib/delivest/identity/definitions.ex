defmodule Delivest.Identity.Definitions do
  @permissions ~w"""
  staff.create staff.read staff.update staff.delete
  roles.create roles.read roles.update roles.delete
  branches.create branches.read branches.update branches.delete
  categories.create categories.read categories.update categories.delete
  products.create products.read products.update products.delete
  catalog.global.manage
  stops.update
  stocks.create stocks.read stocks.update stocks.delete
  promotions.create promotions.read promotions.update promotions.delete
  clients.create clients.read clients.update clients.delete
  segments.read segments.manage segments.network
  marketing.read marketing.manage marketing.delete marketing.network marketing.reports
  orders.create orders.read orders.update orders.delete orders.cook orders.deliver orders.revert
  pos.use
  delivery.read delivery.update
  integrations.read integrations.update
  finance.read finance.update finance.receipts_retry finance.receipts_refund
  franchise.read franchise.update
  statistics.read statistics.network
  logs.read
  admin
  """

  @admin "admin"

  def permissions, do: @permissions

  def admin, do: @admin

  def grantable, do: List.delete(@permissions, @admin)
end
