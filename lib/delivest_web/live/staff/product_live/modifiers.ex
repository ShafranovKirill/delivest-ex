defmodule DelivestWeb.Staff.ProductLive.Modifiers do
  use DelivestWeb, :live_view

  alias Delivest.Identity
  alias Delivest.Net.{Modifier, ModifierGroup, Modifiers}

  on_mount {DelivestWeb.Hooks.Permission, "products.read"}

  @provider "frontpad"

  @impl true
  def mount(_params, _session, socket) do
    staff = socket.assigns.current_staff

    {:ok,
     socket
     |> assign(
       page_title: gettext("Modifiers"),
       branch_id: socket.assigns.current_branch.id,
       can_edit: Identity.can?(staff, "catalog.global.manage"),
       can_article:
         Identity.authorize(staff, "products.update", socket.assigns.current_branch.id) == :ok,
       can_stop: Identity.can?(staff, "stops.update"),
       new_group: to_form(Modifiers.change_group(%ModifierGroup{}), as: :group),
       photo_for: nil,
       expanded_groups: MapSet.new(),
       group_form: nil,
       modifier_form: nil,
       article_modifier: nil,
       article_form: nil
     )
     |> allow_upload(:photo,
       accept: ~w(.png .webp .jpg .jpeg),
       max_entries: 1,
       max_file_size: 5_000_000,
       auto_upload: true,
       progress: &handle_progress/3
     )
     |> load()}
  end

  @impl true
  def handle_event("new_group", _params, socket),
    do: {:noreply, assign(socket, group_form: %ModifierGroup{min: 0, max: 1})}

  def handle_event("edit_group", %{"id" => id}, socket),
    do: {:noreply, assign(socket, group_form: Modifiers.get_group(id))}

  def handle_event("toggle_group", %{"id" => id}, socket) do
    expanded = socket.assigns.expanded_groups

    expanded =
      if MapSet.member?(expanded, id),
        do: MapSet.delete(expanded, id),
        else: MapSet.put(expanded, id)

    {:noreply, assign(socket, expanded_groups: expanded)}
  end

  def handle_event("new_modifier", %{"group_id" => group_id}, socket) do
    {:noreply,
     assign(socket,
       modifier_form: %Modifier{group_id: group_id},
       expanded_groups: MapSet.put(socket.assigns.expanded_groups, group_id)
     )}
  end

  def handle_event("edit_modifier", %{"id" => id}, socket),
    do: {:noreply, assign(socket, modifier_form: Modifiers.get_modifier(id))}

  def handle_event("edit_article", %{"id" => id}, socket) do
    modifier = Modifiers.get_modifier(id)

    if socket.assigns.can_article && modifier do
      article = socket.assigns.articles[modifier.id] || ""

      {:noreply,
       assign(socket,
         article_modifier: modifier,
         article_form: to_form(%{"value" => article}, as: :article)
       )}
    else
      {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  def handle_event("close_form", _params, socket),
    do:
      {:noreply,
       assign(socket,
         group_form: nil,
         modifier_form: nil,
         article_modifier: nil,
         article_form: nil
       )}

  def handle_event("save_group", %{"group" => params}, socket) do
    group = socket.assigns.group_form

    case Modifiers.save_group(
           Identity.fresh_staff(socket.assigns.current_staff),
           group,
           group_attrs(params)
         ) do
      {:ok, _group} ->
        {:noreply,
         socket |> assign(group_form: nil) |> put_flash(:info, gettext("Saved")) |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, errors(changeset))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  def handle_event("delete_group", %{"id" => id}, socket) do
    Modifiers.delete_group(
      Identity.fresh_staff(socket.assigns.current_staff),
      Modifiers.get_group(id)
    )

    {:noreply, load(socket)}
  end

  def handle_event("save_modifier", %{"modifier" => params}, socket) do
    modifier = socket.assigns.modifier_form
    staff = Identity.fresh_staff(socket.assigns.current_staff)
    attrs = Map.put(params, "max_quantity", "1")

    result =
      if socket.assigns.can_edit && modifier,
        do: Modifiers.save_modifier(staff, modifier, attrs),
        else: {:error, :forbidden}

    case result do
      {:ok, _modifier} ->
        {:noreply,
         socket |> assign(modifier_form: nil) |> put_flash(:info, gettext("Saved")) |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, errors(changeset))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  def handle_event("save_article", %{"article" => params}, socket) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)
    branch_id = socket.assigns.branch_id

    result =
      if socket.assigns.article_modifier &&
           Identity.authorize(staff, "products.update", branch_id) == :ok do
        Modifiers.put_crm_id(
          staff,
          socket.assigns.article_modifier,
          branch_id,
          @provider,
          params["value"]
        )
      else
        {:error, :forbidden}
      end

    case result do
      {:ok, _id} ->
        {:noreply,
         socket
         |> assign(article_modifier: nil, article_form: nil)
         |> put_flash(:info, gettext("Saved"))
         |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, errors(changeset))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  def handle_event("pick_photo", %{"id" => id}, socket),
    do: {:noreply, assign(socket, photo_for: id)}

  def handle_event("validate_photo", _params, socket), do: {:noreply, socket}

  def handle_event("remove_photo", %{"id" => id}, socket) do
    case Modifiers.remove_photo(
           Identity.fresh_staff(socket.assigns.current_staff),
           Modifiers.get_modifier(id)
         ) do
      {:ok, _modifier} -> {:noreply, load(socket)}
      {:error, _reason} -> {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  def handle_event("delete_modifier", %{"id" => id}, socket) do
    Modifiers.delete_modifier(
      Identity.fresh_staff(socket.assigns.current_staff),
      Modifiers.get_modifier(id)
    )

    {:noreply, load(socket)}
  end

  def handle_event("stop", %{"id" => id}, socket) do
    Modifiers.stop(
      Identity.fresh_staff(socket.assigns.current_staff),
      socket.assigns.branch_id,
      Modifiers.get_modifier(id),
      :until_resumed
    )

    {:noreply, load(socket)}
  end

  def handle_event("resume", %{"id" => id}, socket) do
    Modifiers.resume(
      Identity.fresh_staff(socket.assigns.current_staff),
      socket.assigns.branch_id,
      Modifiers.get_modifier(id)
    )

    {:noreply, load(socket)}
  end

  defp group_attrs(params) do
    size? = params["is_size"] == "true"

    %{
      "name" => params["name"],
      "is_size" => params["is_size"] || "false",
      "is_active" => params["is_active"] || "false",
      "min" => if(params["required"] == "true", do: "1", else: "0"),
      "max" => if(size?, do: "1", else: params["max"] || "1")
    }
  end

  defp handle_progress(:photo, entry, socket) do
    if entry.done? do
      binary =
        consume_uploaded_entry(socket, entry, fn %{path: path} -> {:ok, File.read!(path)} end)

      modifier = Modifiers.get_modifier(socket.assigns.photo_for)

      case modifier &&
             Modifiers.put_photo(
               Identity.fresh_staff(socket.assigns.current_staff),
               modifier,
               binary
             ) do
        {:ok, _modifier} ->
          {:noreply, socket |> put_flash(:info, gettext("Saved")) |> load()}

        {:error, :invalid_image} ->
          {:noreply, put_flash(socket, :error, gettext("Could not read the image"))}

        _ ->
          {:noreply, put_flash(socket, :error, gettext("Could not save the image, try again"))}
      end
    else
      {:noreply, socket}
    end
  end

  defp load(socket) do
    groups = Modifiers.list_groups()
    ids = for g <- groups, m <- g.modifiers, do: m.id

    assign(socket,
      groups: groups,
      stopped: Modifiers.stopped_ids(socket.assigns.branch_id),
      articles: Modifiers.crm_ids(ids, @provider, socket.assigns.branch_id)
    )
  end

  defp errors(changeset) do
    Enum.map_join(changeset.errors, ", ", fn {field, {message, _opts}} ->
      "#{field}: #{message}"
    end)
  end

  defp rule_text(%{min: min, max: max} = group) do
    rule =
      cond do
        min >= 1 and max == 1 -> gettext("Required: the customer picks one.")
        min >= 1 -> gettext("Required: the customer picks from 1 to %{count}.", count: max)
        max == 1 -> gettext("Optional: the customer may pick one.")
        true -> gettext("Optional: the customer may pick up to %{count}.", count: max)
      end

    if group.is_size, do: "#{rule} #{gettext("Shown as a size switch.")}", else: rule
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_toolbar id="modifiers-toolbar" title={gettext("Modifiers")}>
      <:primary_action>
        <.button
          :if={@can_edit}
          type="button"
          phx-click="new_group"
          variant="primary"
          class="staff-button-sm"
        >
          <.icon name="hero-plus" class="size-4" />
          {gettext("Add group")}
        </.button>
      </:primary_action>
    </.page_toolbar>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <form :if={@can_edit} id="photo-upload" phx-change="validate_photo" class="hidden">
        <.live_file_input upload={@uploads.photo} />
      </form>

      <details
        class="rounded-box border border-base-300 bg-base-100 group"
        open={@groups == []}
      >
        <summary class="flex cursor-pointer items-center justify-between gap-3 p-4 font-semibold">
          {gettext("How modifiers work")}
          <.icon name="hero-chevron-down" class="size-4 transition-transform group-open:rotate-180" />
        </summary>
        <div class="space-y-3 border-t border-base-200 p-4 text-sm text-base-content/80">
          <p>
            {gettext(
              "A modifier is a choice the customer makes on a product: size, dough, sauce, extra cheese. The choice changes the price and goes to the kitchen, the receipt and the cash register together with the dish."
            )}
          </p>
          <ol class="list-decimal space-y-2 pl-5">
            <li>
              <b>{gettext("Group")}</b>
              — {gettext(
                "a question to the customer: «Size», «Dough», «Extras». Tick «Required» if something must be chosen and set the maximum for extras. A group is made once and attached to any number of products."
              )}
            </li>
            <li>
              <b>{gettext("Modifier")}</b>
              — {gettext(
                "one answer in the group with its own price and photo: «30 cm» +0, «Jam» +80. It can be taken once per product. Sizes are shown without a price, extras with «+price»."
              )}
            </li>
            <li>
              {gettext(
                "Open a product in the catalog and tick the groups it has. The customer sees them in the product card before adding it to the cart."
              )}
            </li>
          </ol>
          <p>
            <b>{gettext("Stop")}</b>
            — {gettext(
              "temporarily hides the modifier from customers and aggregators, for example when an ingredient ran out. The product itself stays on sale."
            )}
          </p>
          <p>
            <b>{gettext("Frontpad article")}</b>
            — {gettext(
              "the code of the modifier in the cash register. Without it the order reaches Frontpad without this modifier."
            )}
          </p>
        </div>
      </details>

      <.empty_state :if={@groups == []} title={gettext("No modifier groups yet")} />

      <div :if={@groups != []} class="staff-card overflow-x-auto" data-slot="table-container">
        <table class="staff-table" data-slot="table">
          <thead>
            <tr>
              <th scope="col">{gettext("Group")}</th>
              <th scope="col">{gettext("Selection limits")}</th>
              <th scope="col">{gettext("Status")}</th>
              <th :if={@can_edit} scope="col"><span class="sr-only">{gettext("Actions")}</span></th>
            </tr>
          </thead>
          <tbody>
            <%= for group <- @groups do %>
              <% expanded = MapSet.member?(@expanded_groups, group.id) %>
              <tr id={"group-#{group.id}"}>
                <td>
                  <.button
                    type="button"
                    variant="outline"
                    class="staff-button-sm"
                    aria-expanded={to_string(expanded)}
                    aria-controls={"group-modifiers-#{group.id}"}
                    phx-click="toggle_group"
                    phx-value-id={group.id}
                  >
                    <.icon
                      name={if expanded, do: "hero-chevron-down", else: "hero-chevron-right"}
                      class="size-4"
                    />
                    {group.name}
                  </.button>
                </td>
                <td>{rule_text(group)}</td>
                <td>{if group.is_active, do: gettext("Active"), else: gettext("Inactive")}</td>
                <td :if={@can_edit}>
                  <div class="flex flex-wrap items-center gap-1">
                    <.button
                      type="button"
                      phx-click="new_modifier"
                      phx-value-group_id={group.id}
                      variant="outline"
                      class="staff-button-sm"
                    >
                      <.icon name="hero-plus" class="size-4" />
                      {gettext("Add modifier")}
                    </.button>
                    <.button
                      type="button"
                      phx-click="edit_group"
                      phx-value-id={group.id}
                      variant="outline"
                      class="staff-button-sm"
                    >
                      <.icon name="hero-pencil-square" class="size-4" />
                      {gettext("Edit group")}
                    </.button>
                    <.button
                      type="button"
                      phx-click="delete_group"
                      phx-value-id={group.id}
                      data-confirm={gettext("Delete the group with its modifiers?")}
                      variant="danger"
                      class="staff-button-sm"
                    >
                      <.icon name="hero-trash" class="size-4" />
                    </.button>
                  </div>
                </td>
              </tr>
              <tr id={"group-modifiers-#{group.id}"} hidden={!expanded}>
                <td colspan={if @can_edit, do: 4, else: 3}>
                  <p :if={group.modifiers == []} class="text-sm text-base-content/50">
                    {gettext("No modifiers in this group yet")}
                  </p>

                  <.table
                    :if={group.modifiers != []}
                    id={"modifier-table-#{group.id}"}
                    rows={group.modifiers}
                    row_id={fn modifier -> "modifier-#{modifier.id}" end}
                  >
                    <:col :let={modifier} label={gettext("Photo")}>
                      <div class="flex items-center gap-1">
                        <.button
                          :if={@can_edit}
                          type="button"
                          phx-click={
                            JS.push("pick_photo", value: %{id: modifier.id})
                            |> JS.dispatch("click", to: "##{@uploads.photo.ref}")
                          }
                          aria-label={gettext("Photo") <> ": " <> modifier.name}
                          variant="outline"
                          class="staff-icon-button staff-button-sm overflow-hidden p-0"
                        >
                          <img
                            :if={modifier.photo_key}
                            src={Modifiers.photo_url(modifier)}
                            class="size-full object-cover"
                            alt=""
                          />
                          <.icon :if={!modifier.photo_key} name="hero-photo" class="size-5" />
                        </.button>
                        <img
                          :if={!@can_edit && modifier.photo_key}
                          src={Modifiers.photo_url(modifier)}
                          class="size-10 rounded object-cover"
                          alt={modifier.name}
                        />
                        <.button
                          :if={@can_edit && modifier.photo_key}
                          type="button"
                          phx-click="remove_photo"
                          phx-value-id={modifier.id}
                          title={gettext("Remove photo")}
                          aria-label={gettext("Remove photo")}
                          variant="outline"
                          class="staff-button-xs"
                        >
                          <.icon name="hero-x-mark" class="size-4" />
                        </.button>
                      </div>
                    </:col>
                    <:col :let={modifier} label={gettext("Name")}>
                      <span class="font-medium">{modifier.name}</span>
                      <span
                        :if={modifier.is_default}
                        class="staff-badge staff-badge-sm staff-badge-primary staff-badge-outline ml-1"
                      >
                        {gettext("By default")}
                      </span>
                    </:col>
                    <:col :let={modifier} label={gettext("Surcharge")} numeric>
                      {Delivest.Money.format(modifier.price)}
                    </:col>
                    <:col :let={modifier} label={gettext("Status")}>
                      <span class="staff-badge staff-badge-outline">
                        {cond do
                          MapSet.member?(@stopped, modifier.id) -> gettext("Stopped")
                          modifier.is_active && group.is_active -> gettext("Active")
                          true -> gettext("Inactive")
                        end}
                      </span>
                    </:col>
                    <:action :let={modifier}>
                      <div class="flex flex-wrap gap-1">
                        <.button
                          :if={@can_stop}
                          type="button"
                          phx-click={
                            if MapSet.member?(@stopped, modifier.id), do: "resume", else: "stop"
                          }
                          phx-value-id={modifier.id}
                          variant={
                            if(MapSet.member?(@stopped, modifier.id), do: "danger", else: "outline")
                          }
                          class="staff-button-sm"
                        >
                          {if MapSet.member?(@stopped, modifier.id),
                            do: gettext("Resume"),
                            else: gettext("Stop")}
                        </.button>
                        <.button
                          :if={@can_edit}
                          id={"modifier-edit-#{modifier.id}"}
                          type="button"
                          phx-click="edit_modifier"
                          phx-value-id={modifier.id}
                          variant="icon"
                          class="staff-button-sm"
                          title={gettext("Edit")}
                          aria-label={gettext("Edit %{name}", name: modifier.name)}
                        >
                          <.icon name="hero-pencil-square" class="size-4" />
                        </.button>
                        <.button
                          :if={@can_article}
                          id={"modifier-article-#{modifier.id}"}
                          type="button"
                          phx-click="edit_article"
                          phx-value-id={modifier.id}
                          variant="outline"
                          class="staff-button-sm"
                        >
                          {gettext("Frontpad article")}
                        </.button>
                        <.button
                          :if={@can_edit}
                          type="button"
                          phx-click="delete_modifier"
                          phx-value-id={modifier.id}
                          data-confirm={gettext("Delete the modifier?")}
                          aria-label={gettext("Delete %{name}", name: modifier.name)}
                          variant="danger"
                          class="staff-icon-button staff-button-sm"
                        >
                          <.icon name="hero-trash" class="size-4" />
                        </.button>
                      </div>
                    </:action>
                  </.table>
                </td>
              </tr>
            <% end %>
          </tbody>
        </table>
      </div>

      <.slide_over
        id="group-modal"
        show={@group_form != nil}
        title={
          if @group_form && @group_form.id, do: gettext("Edit group"), else: gettext("New group")
        }
        on_close={JS.push("close_form")}
      >
        <form
          :if={@group_form}
          id="group-form"
          data-staff-dirty
          phx-submit="save_group"
          class="mt-4 space-y-4"
        >
          <.input
            name="group[name]"
            value={@group_form.name}
            label={gettext("Group")}
            placeholder={gettext("Size")}
          />
          <.input
            name="group[required]"
            type="checkbox"
            checked={@group_form.min >= 1}
            label={gettext("Required: the customer must pick something")}
          />
          <.input
            name="group[is_size]"
            type="checkbox"
            checked={@group_form.is_size}
            label={gettext("Size (shown as a switch, one choice)")}
          />
          <.input
            name="group[max]"
            type="number"
            value={@group_form.max}
            label={gettext("Maximum choices (ignored for a size)")}
          />
          <.input
            :if={@group_form.id}
            name="group[is_active]"
            type="checkbox"
            checked={@group_form.is_active}
            label={gettext("Active")}
          />
          <input :if={!@group_form.id} type="hidden" name="group[is_active]" value="true" />
          <div class="flex justify-end gap-2">
            <.button
              type="button"
              variant="outline"
              class="staff-button-sm"
              phx-click={JS.dispatch("click", to: "#group-modal-sheet [data-sheet-close]")}
            >
              {gettext("Cancel")}
            </.button>
            <.button
              type="submit"
              variant="primary"
              class="staff-button-sm"
              phx-disable-with={gettext("Saving...")}
            >{gettext("Save")}</.button>
          </div>
        </form>
      </.slide_over>

      <.slide_over
        id="modifier-modal"
        show={@modifier_form != nil}
        title={
          if @modifier_form && @modifier_form.id,
            do: gettext("Edit modifier"),
            else: gettext("New modifier")
        }
        on_close={JS.push("close_form")}
      >
        <form
          :if={@modifier_form}
          id="modifier-form"
          data-staff-dirty
          phx-submit="save_modifier"
          class="mt-4 space-y-4"
        >
          <.input name="modifier[name]" value={@modifier_form.name} label={gettext("Name")} />
          <.input
            name="modifier[price]"
            value={Delivest.Money.input(@modifier_form.price)}
            label={gettext("Price")}
          />
          <.input
            name="modifier[is_default]"
            type="checkbox"
            checked={@modifier_form.is_default}
            label={gettext("By default")}
          />
          <input
            :if={!@modifier_form.id}
            type="hidden"
            name="modifier[group_id]"
            value={@modifier_form.group_id}
          />
          <div class="flex justify-end gap-2">
            <.button
              type="button"
              variant="outline"
              class="staff-button-sm"
              phx-click={JS.dispatch("click", to: "#modifier-modal-sheet [data-sheet-close]")}
            >
              {gettext("Cancel")}
            </.button>
            <.button
              type="submit"
              variant="primary"
              class="staff-button-sm"
              phx-disable-with={gettext("Saving...")}
            >{gettext("Save")}</.button>
          </div>
        </form>
      </.slide_over>

      <.slide_over
        id="article-modal"
        show={@article_form != nil}
        title={gettext("Frontpad article")}
        on_close={JS.push("close_form")}
      >
        <.form
          :if={@article_form}
          for={@article_form}
          id="article-form"
          data-staff-dirty
          phx-submit="save_article"
          class="mt-4 space-y-4"
        >
          <.input field={@article_form[:value]} label={gettext("Frontpad article")} />
          <div class="flex justify-end gap-2">
            <.button
              type="button"
              variant="outline"
              phx-click={JS.dispatch("click", to: "#article-modal-sheet [data-sheet-close]")}
            >
              {gettext("Cancel")}
            </.button>
            <.button type="submit" variant="primary" phx-disable-with={gettext("Saving...")}>
              {gettext("Save")}
            </.button>
          </div>
        </.form>
      </.slide_over>
    </div>
    """
  end
end
