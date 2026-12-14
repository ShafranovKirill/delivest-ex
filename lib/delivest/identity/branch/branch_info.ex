defmodule Delivest.Identity.Branch.BranchInfo do
  use Ecto.Schema
  import Ecto.Changeset

  alias Delivest.Identity.Branch.{
    CourierSettings,
    FulfillmentSettings,
    IntakeSettings,
    KitchenSettings,
    LoyaltySettings,
    PaymentSettings,
    YcartSettings,
    VkAdsSettings
  }

  alias Delivest.Integrations.Crm.BranchSettings
  alias Delivest.Oms.OrderTiming.Settings, as: TimingSettings
  alias Delivest.Identity

  use Gettext, backend: DelivestWeb.Gettext

  @type t :: %__MODULE__{}
  @order_clock ~r/\A(?:[01]\d|2[0-3]):[0-5]\d\z/

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "branch_info" do
    field :address, :string
    field :city, :string
    field :latitude, :float
    field :longitude, :float
    field :phone_number, :string
    field :delivery_time, :integer
    field :manual_rating, :float
    field :working_hours, :map, default: %{}
    field :special_hours, :map, default: %{}
    field :vk_url, :string
    field :whatsapp_url, :string
    field :instagram_url, :string
    field :board_token, :string
    field :timezone, :string
    field :maintenance_enabled, :boolean, default: false
    field :frontpad_stop_request_id, :integer
    embeds_one :crm, BranchSettings, on_replace: :update
    embeds_one :fiscal, Delivest.Fiscal.BranchSettings, on_replace: :update

    embeds_one :printing, Delivest.Printing.Settings,
      on_replace: :update,
      defaults_to_struct: true

    embeds_one :channels, Delivest.Integrations.Channels.BranchSettings, on_replace: :update
    embeds_one :ycart_settings, YcartSettings, on_replace: :update
    embeds_one :vk_ads, VkAdsSettings, on_replace: :update
    embeds_one :kitchen, KitchenSettings, on_replace: :update, defaults_to_struct: true
    embeds_one :timing, TimingSettings, on_replace: :update, defaults_to_struct: true

    embeds_one :fulfillment, FulfillmentSettings,
      on_replace: :update,
      defaults_to_struct: true

    embeds_one :intake, IntakeSettings, on_replace: :update, defaults_to_struct: true
    embeds_one :couriers, CourierSettings, on_replace: :update, defaults_to_struct: true
    embeds_one :payments, PaymentSettings, on_replace: :update, defaults_to_struct: true
    embeds_one :loyalty, LoyaltySettings, on_replace: :update, defaults_to_struct: true

    embeds_one :yandex_delivery, Delivest.Integrations.YandexDelivery.Settings,
      on_replace: :update

    belongs_to :branch, Delivest.Identity.Branch

    timestamps()
  end

  def special_hours_changeset(branch_info, special_hours) do
    change(branch_info, special_hours: special_hours)
  end

  def order_cutoff?(value), do: is_binary(value) and value =~ @order_clock

  def board_token_changeset(branch_info, token) do
    branch_info
    |> change(board_token: token)
    |> unique_constraint(:board_token)
  end

  def changeset(branch_info, attrs) do
    branch_info
    |> cast(
      attrs,
      [
        :address,
        :city,
        :latitude,
        :longitude,
        :phone_number,
        :delivery_time,
        :manual_rating,
        :working_hours,
        :vk_url,
        :whatsapp_url,
        :instagram_url,
        :timezone,
        :maintenance_enabled,
        :branch_id
      ],
      empty_values: [nil, ""]
    )
    |> cast_embed(:crm, with: &BranchSettings.changeset/2)
    |> cast_embed(:fiscal, with: &Delivest.Fiscal.BranchSettings.changeset/2)
    |> cast_embed(:printing, with: &Delivest.Printing.Settings.changeset/2)
    |> cast_embed(:channels, with: &Delivest.Integrations.Channels.BranchSettings.changeset/2)
    |> cast_embed(:ycart_settings, with: &YcartSettings.changeset/2)
    |> cast_embed(:vk_ads, with: &VkAdsSettings.changeset/2)
    |> cast_embed(:kitchen, with: &KitchenSettings.changeset/2)
    |> cast_embed(:timing, with: &TimingSettings.changeset/2)
    |> cast_embed(:fulfillment, with: &FulfillmentSettings.changeset/2)
    |> cast_embed(:intake, with: &IntakeSettings.changeset/2)
    |> cast_embed(:loyalty, with: &LoyaltySettings.changeset/2)
    |> cast_embed(:couriers, with: &CourierSettings.changeset/2)
    |> cast_embed(:payments, with: &PaymentSettings.changeset/2)
    |> cast_embed(:yandex_delivery,
      with: &Delivest.Integrations.YandexDelivery.Settings.changeset/2
    )
    |> validate_required([:branch_id])
    |> Delivest.LocalTime.validate_timezone(:timezone)
    |> validate_length(:city, max: 100)
    |> validate_number(:latitude, greater_than_or_equal_to: -90, less_than_or_equal_to: 90)
    |> validate_number(:longitude, greater_than_or_equal_to: -180, less_than_or_equal_to: 180)
    |> validate_number(:manual_rating, greater_than_or_equal_to: 1, less_than_or_equal_to: 5)
    |> validate_number(:delivery_time, greater_than: 0, less_than_or_equal_to: 600)
    |> validate_format(:phone_number, Identity.phone_regex(),
      message:
        dgettext_noop(
          "errors",
          "The number must be in the format +7XXXXXXXXXX"
        )
    )
  end

  def phone_regex, do: ~r/^\+7\d{10}$/
end
