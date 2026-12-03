defmodule DelivestWeb.Staff.ClientLive.ClientCodesComponent do
  use DelivestWeb, :live_component

  alias Delivest.Promo
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  @impl true
  def update(assigns, socket) do
    form = to_form(%{"promotion_id" => "", "uses" => "1"}, as: :issue)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(
       promotions: Promo.list_personal_promotions(assigns.branch_id),
       issued: nil,
       form: form
     )
     |> load_codes()}
  end

  @impl true
  def handle_event("issue", %{"issue" => %{"promotion_id" => id} = params}, socket) do
    %{current_staff: staff, branch_id: branch_id, client: client} = socket.assigns

    with {:ok, promotion} <- Promo.get_promotion(staff, branch_id, id),
         {:ok, code} <- Promo.issue_code(staff, promotion, client, uses(params["uses"])) do
      {:noreply,
       socket |> assign(issued: code) |> load_codes() |> push_event("staff:form-saved", %{})}
    else
      _ -> {:noreply, put_flash(socket, :error, gettext("Failed to issue a code"))}
    end
  end

  def handle_event("revoke", %{"id" => id}, socket) do
    client_id = socket.assigns.client.id

    with {:ok, %{client_id: ^client_id} = code} <-
           Promo.get_issued_code(socket.assigns.branch_id, id),
         {:ok, _code} <- Promo.revoke_code(socket.assigns.current_staff, code) do
      {:noreply, load_codes(socket)}
    else
      _ -> {:noreply, socket}
    end
  end

  defp load_codes(socket),
    do:
      assign(socket,
        codes: Promo.list_client_codes(socket.assigns.client.id, socket.assigns.branch_id)
      )

  defp uses(value) do
    case Integer.parse(to_string(value)) do
      {uses, ""} when uses > 0 -> uses
      _ -> nil
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} data-slot="card" class="staff-card p-4 space-y-3">
      <h2 class="font-bold">{gettext("Personal promo codes")}</h2>

      <.empty_state
        :if={@promotions == []}
        class="py-3"
        title={gettext("Create a promotion with personal codes in this branch first.")}
      />

      <.form
        :if={@promotions != []}
        for={@form}
        id="client-issue-code"
        data-staff-dirty
        phx-submit="issue"
        phx-target={@myself}
        class="space-y-2"
      >
        <.input
          field={@form[:promotion_id]}
          type="select"
          label={gettext("Promotion")}
          options={Enum.map(@promotions, &{&1.name, &1.id})}
        />
        <div class="flex flex-wrap items-end gap-2">
          <div class="w-24">
            <.input
              field={@form[:uses]}
              type="number"
              min="1"
              label={gettext("Uses")}
            />
          </div>
          <button
            type="submit"
            class="staff-button staff-button-primary"
            phx-disable-with={gettext("Saving...")}
          >
            <.icon name="hero-ticket" class="size-4" /> {gettext("Issue code")}
          </button>
        </div>
      </.form>

      <div :if={@issued} class="staff-alert staff-alert-neutral" role="status">
        <span class="font-mono font-bold text-base select-all">{@issued.code}</span>
      </div>

      <.table id="client-personal-code-rows" rows={@codes}>
        <:col :let={code} label={gettext("Code")}>
          <p class="font-mono font-bold">{code.code}</p>
        </:col>
        <:col :let={code} label={gettext("Promotion")}>
          {code.promotion.name}
          <p class="text-xs staff-muted">
            {OrderHelpers.local_datetime(code.inserted_at)}
          </p>
        </:col>
        <:action :let={code}>
          <button
            type="button"
            phx-click="revoke"
            phx-value-id={code.id}
            phx-target={@myself}
            data-confirm={gettext("Revoke this code?")}
            class="staff-button staff-button-ghost staff-icon-button text-error"
            aria-label={gettext("Revoke this code?")}
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </:action>
      </.table>
    </section>
    """
  end
end
