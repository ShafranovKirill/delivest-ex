defmodule DelivestWeb.Staff.MarketingLive.PolicyEditor do
  use DelivestWeb, :html

  alias Delivest.Identity

  attr :branches, :list, required: true
  attr :channels, :any, required: true
  attr :client_results, :any, required: true
  attr :client_search_form, :any, required: true
  attr :current_staff, :any, required: true
  attr :draft, :any, required: true
  attr :excluded_clients, :any, required: true
  attr :excluded_segments, :any, required: true
  attr :exclusions_reset?, :any, required: true
  attr :form, Phoenix.HTML.Form, required: true
  attr :live_action, :atom, required: true
  attr :policy, :any, required: true
  attr :promotion_search_form, :any, required: true
  attr :promotions, :any, required: true
  attr :segment_after, :any, required: true
  attr :segment_results, :any, required: true
  attr :segment_search_form, :any, required: true
  attr :segments, :any, required: true
  attr :selected_branches, :any, required: true
  attr :step, :integer, required: true

  def fields(assigns) do
    ~H"""
    <section
      id="marketing-policy-wizard"
      class="rounded-2xl border border-base-300 bg-base-100 text-base-content p-6 shadow-sm"
    >
      <p
        :if={@live_action == :edit and @policy.status == :paused}
        id="marketing-paused-edit-note"
        class="mb-4 rounded-xl border border-info/30 bg-info/10 p-4 text-sm"
      >
        {gettext(
          "Changes will apply to future issues. Previously issued rewards remain; this policy stays paused until you activate it."
        )}
      </p>
      <p
        :if={@live_action == :edit and not is_nil(@policy.activated_at)}
        id="marketing-immutable-note"
        class="mb-4 rounded-xl border border-base-300 bg-base-200 p-4 text-sm text-base-content/70"
      >
        {gettext(
          "Scope, selected branches, and first-run audience are fixed after the policy has started."
        )}
      </p>
      <p class="mb-4 text-sm text-base-content/60">{gettext("Step %{step} of 5", step: @step)}</p>
      <p
        :if={@exclusions_reset?}
        id="marketing-exclusions-reset"
        class="mb-4 rounded-xl bg-warning/10 p-3 text-sm text-base-content"
      >
        {gettext(
          "Exclusions were cleared because the audience or branches changed. Review them again."
        )}
      </p>
      <.form
        :if={@step == 1}
        for={@form}
        id="marketing-policy-audience"
        phx-change="change"
        data-staff-dirty
        phx-submit="next"
        class="grid gap-4 md:grid-cols-2"
      >
        <h2 class="md:col-span-2 text-lg font-semibold">{gettext("Audience")}</h2>
        <.input field={@form[:name]} type="text" label={gettext("Policy name")} required />
        <.input
          :if={@live_action == :new or is_nil(@policy.activated_at)}
          field={@form[:scope]}
          type="select"
          label={gettext("Scope")}
          options={[
            {gettext("Selected branches"), "branches"},
            {gettext("Entire network"), "franchise"}
          ]}
        />
        <div
          :if={@live_action == :edit and not is_nil(@policy.activated_at)}
          class="staff-field mb-2 w-full"
        >
          <span class="staff-field-label staff-label-text font-bold">{gettext("Scope")}</span>
          <p class="rounded-lg border border-base-300 bg-base-200 px-3 py-2 text-sm">
            {scope_label(@policy.scope)}
          </p>
        </div>
        <div class="staff-combobox-field min-w-0">
          <.input
            field={@form[:segment_id]}
            type="select"
            label={gettext("Audience segment")}
            options={[{gettext("Select a segment"), ""} | Enum.map(@segments, &{&1.name, &1.id})]}
          />
          <div
            id="marketing-segment-picker"
            phx-hook="StaffSelectCombobox"
            phx-update="ignore"
            data-module={~p"/assets/js/shadcn_combobox.js"}
            data-select={@form[:segment_id].id}
            data-label={gettext("Audience segment")}
            data-empty={gettext("Nothing found")}
          >
          </div>
        </div>
        <.link
          :if={@draft["segment_id"] != "" and Identity.can?(@current_staff, "segments.read")}
          navigate={~p"/staff/segments/#{@draft["segment_id"]}"}
          class="staff-link staff-link-primary"
        >
          {gettext("Open audience segment")}
        </.link>
        <button
          :if={@segment_after}
          type="button"
          id="marketing-more-segments"
          phx-click="more_segments"
          class="staff-button staff-button-outline"
        >{gettext("More segments")}</button>
        <div class="md:col-span-2 rounded-xl bg-base-200 p-4">
          <p class="mb-2 font-medium">{gettext("Policy branches")}</p>
          <div class="flex flex-wrap gap-2">
            <button
              :for={branch <- @branches}
              :if={@live_action == :new or is_nil(@policy.activated_at)}
              type="button"
              phx-click="toggle_branch"
              phx-value-id={branch.id}
              aria-pressed={to_string(branch.id in @selected_branches)}
              class={[
                "rounded-full border px-3 py-1 text-sm transition",
                branch.id in @selected_branches && "border-primary bg-primary/10 text-primary"
              ]}
            >{branch.name}</button>
            <span
              :for={branch <- (@policy && @policy.branches) || []}
              :if={@live_action == :edit and not is_nil(@policy.activated_at)}
              class="staff-badge staff-badge-outline"
            >{branch.name}</span>
          </div>
          <p class="mt-2 text-xs text-base-content/60">
            {gettext("A network-wide policy does not need selected branches.")}
          </p>
        </div>
        <button id="marketing-next-audience" class="staff-button staff-button-primary md:col-span-2">{gettext(
          "Next"
        )}</button>
      </.form>

      <div :if={@step == 2} class="space-y-4">
        <.form
          for={@form}
          id="marketing-policy-reward"
          phx-change="choose_reward_branch"
          data-staff-dirty
          phx-submit="next"
          class="grid gap-4 md:grid-cols-2"
        >
          <h2 class="md:col-span-2 text-lg font-semibold">{gettext("Reward")}</h2>
          <.input
            field={@form[:reward_branch_id]}
            type="select"
            label={gettext("Reward branch")}
            options={[{gettext("Select a branch"), ""} | Enum.map(@branches, &{&1.name, &1.id})]}
          />
          <.input
            field={@form[:bonus_amount]}
            type="number"
            label={gettext("Bonus points")}
            min="1"
          />
          <.input
            field={@form[:promotion_id]}
            type="select"
            label={gettext("Active personal promotion")}
            options={[{gettext("No promotion"), ""} | @promotions]}
          />
          <p class="md:col-span-2 text-xs text-base-content/60">
            {gettext("Choose one reward. A promo code expires with the policy reward.")}
          </p>
          <div class="md:col-span-2 flex gap-2">
            <button type="button" phx-click="back" class="staff-button staff-button-outline">{gettext(
              "Back"
            )}</button>
            <button id="marketing-next-reward" class="staff-button staff-button-primary">{gettext(
              "Next"
            )}</button>
          </div>
        </.form>
        <.form
          for={@promotion_search_form}
          id="marketing-promotion-search"
          phx-submit="search_promotions"
          class="flex gap-2"
        >
          <.input
            field={@promotion_search_form[:query]}
            type="text"
            label={gettext("Search promotions by name")}
          />
          <button class="staff-button staff-button-outline self-end">{gettext("Search")}</button>
        </.form>
      </div>

      <.form
        :if={@step == 3}
        for={@form}
        id="marketing-policy-message"
        phx-change="change"
        data-staff-dirty
        phx-submit="next"
        class="grid gap-4 md:grid-cols-2"
      >
        <h2 class="md:col-span-2 text-lg font-semibold">{gettext("Notification")}</h2>
        <div class="md:col-span-2">
          <p class="mb-2 font-medium">{gettext("Channels")}</p>
          <.link
            :if={Identity.can?(@current_staff, "franchise.update")}
            id="marketing-network-push-limits"
            href={~p"/staff/franchise/communications"}
            target="_blank"
            rel="noopener"
            class="staff-link mb-2 block text-sm"
          >
            {gettext("Network push frequency (opens in a new tab)")}
          </.link>
          <button
            :for={
              {id, title} <- [
                {"in_app", gettext("On site")},
                {"push", gettext("Browser push")},
                {"native_push", gettext("Android push")},
                {"sms", gettext("SMS (unavailable)")}
              ]
            }
            type="button"
            phx-click="toggle_channel"
            phx-value-id={id}
            aria-pressed={to_string(id in @channels)}
            class={[
              "mr-2 rounded-full border px-3 py-1 text-sm",
              id in @channels && "border-primary bg-primary/10 text-primary"
            ]}
          >{title}</button>
        </div>
        <.input field={@form[:message_title]} type="text" label={gettext("Message title")} required />
        <.input
          field={@form[:message_body]}
          type="textarea"
          label={gettext("Message body")}
          required
        />
        <div class="md:col-span-2 flex gap-2">
          <button type="button" phx-click="back" class="staff-button staff-button-outline">{gettext(
            "Back"
          )}</button>
          <button id="marketing-next-message" class="staff-button staff-button-primary">{gettext(
            "Next"
          )}</button>
        </div>
      </.form>

      <.form
        :if={@step == 4}
        for={@form}
        id="marketing-policy-limits"
        phx-change="change"
        data-staff-dirty
        phx-submit="next"
        class="grid gap-4 md:grid-cols-2"
      >
        <h2 class="md:col-span-2 text-lg font-semibold">{gettext("Limits and first run")}</h2>
        <.input
          field={@form[:inactivity_days]}
          type="number"
          min="1"
          label={gettext("Days since last completed order")}
          required
        />
        <.input
          field={@form[:reward_ttl_days]}
          type="number"
          min="1"
          label={gettext("Reward duration, days")}
          required
        />
        <.input
          field={@form[:attribution_days]}
          type="number"
          min="1"
          label={gettext("Observation window, days")}
          required
        />
        <.input
          :if={@live_action == :new or is_nil(@policy.activated_at)}
          field={@form[:experiment_mode]}
          type="select"
          label={gettext("Control group goal")}
          options={[
            {gettext("No control group"), "none"},
            {gettext("Measure message effect"), "message"},
            {gettext("Measure offer effect"), "offer"}
          ]}
        />
        <.input
          :if={@live_action == :new or is_nil(@policy.activated_at)}
          field={@form[:holdout_percent]}
          type="number"
          min="0"
          max="50"
          label={gettext("Control share, %")}
        />
        <p :if={@live_action == :edit and not is_nil(@policy.activated_at)} class="text-sm">
          {gettext("Control group")}: {@policy.experiment_mode}, {@policy.holdout_percent}%
        </p>
        <.input
          :if={@live_action == :new or is_nil(@policy.activated_at)}
          field={@form[:initial_mode]}
          type="select"
          label={gettext("First run")}
          options={[
            {gettext("Future participants only"), "future_only"},
            {gettext("All current audience"), "all_current"}
          ]}
        />
        <div
          :if={@live_action == :edit and not is_nil(@policy.activated_at)}
          class="staff-field mb-2 w-full"
        >
          <span class="staff-field-label staff-label-text font-bold">{gettext("First run")}</span>
          <p class="rounded-lg border border-base-300 bg-base-200 px-3 py-2 text-sm">
            {initial_mode_label(@policy.initial_mode)}
          </p>
        </div>
        <.input
          field={@form[:max_issues]}
          type="number"
          min="1"
          label={gettext("Issue limit (optional)")}
        />
        <div class="md:col-span-2 flex gap-2">
          <button type="button" phx-click="back" class="staff-button staff-button-outline">{gettext(
            "Back"
          )}</button>
          <button id="marketing-next-limits" class="staff-button staff-button-primary">{gettext(
            "Review"
          )}</button>
        </div>
      </.form>

      <div
        :if={@step == 4}
        id="marketing-exclusions"
        class="mt-6 grid gap-5 border-t border-base-300 pt-5 md:grid-cols-2"
      >
        <div class="space-y-3">
          <h3 class="font-semibold">{gettext("Exclude customers")}</h3>
          <.form
            for={@client_search_form}
            id="marketing-client-search"
            phx-submit="search_excluded_clients"
            class="flex items-end gap-2"
          >
            <.input
              field={@client_search_form[:query]}
              type="text"
              minlength="2"
              label={gettext("Search customers by name or phone")}
            />
            <button class="staff-button staff-button-outline">{gettext("Search")}</button>
          </.form>
          <p :if={@draft["segment_id"] == ""} class="text-sm text-base-content/60">
            {gettext("Choose an audience segment before searching.")}
          </p>
          <div id="marketing-client-results" class="flex flex-wrap gap-2">
            <button
              :for={client <- @client_results}
              type="button"
              phx-click="add_excluded_client"
              phx-value-id={client.id}
              class="staff-button staff-button-outline staff-button-sm"
            >{client.label}</button>
          </div>
          <.empty_state
            :if={@excluded_clients == []}
            class="py-3"
            title={gettext("No customers excluded")}
          />
          <.table
            :if={@excluded_clients != []}
            id="marketing-excluded-clients"
            rows={@excluded_clients}
          >
            <:col :let={client} label={gettext("Client")}>
              <button
                type="button"
                phx-click="remove_excluded_client"
                phx-value-id={client.id}
                aria-label={gettext("Remove %{name}", name: client.label)}
                class="staff-button staff-button-ghost staff-button-sm text-error"
              >{client.label} ×</button>
            </:col>
          </.table>
        </div>
        <div class="space-y-3">
          <h3 class="font-semibold">{gettext("Exclude groups")}</h3>
          <.form
            for={@segment_search_form}
            id="marketing-segment-search"
            phx-submit="search_excluded_segments"
            class="flex items-end gap-2"
          >
            <.input
              field={@segment_search_form[:query]}
              type="text"
              minlength="2"
              label={gettext("Search groups by name")}
            />
            <button class="staff-button staff-button-outline">{gettext("Search")}</button>
          </.form>
          <div id="marketing-segment-results" class="flex flex-wrap gap-2">
            <button
              :for={segment <- @segment_results}
              type="button"
              phx-click="add_excluded_segment"
              phx-value-id={segment.id}
              class="staff-button staff-button-outline staff-button-sm"
            >{segment.label}</button>
          </div>
          <.empty_state
            :if={@excluded_segments == []}
            class="py-3"
            title={gettext("No groups excluded")}
          />
          <.table
            :if={@excluded_segments != []}
            id="marketing-excluded-segments"
            rows={@excluded_segments}
          >
            <:col :let={segment} label={gettext("Audience segment")}>
              <button
                type="button"
                phx-click="remove_excluded_segment"
                phx-value-id={segment.id}
                aria-label={gettext("Remove %{name}", name: segment.label)}
                class="staff-button staff-button-ghost staff-button-sm text-error"
              >{segment.label} ×</button>
            </:col>
          </.table>
        </div>
      </div>

      <div :if={@step == 5} id="marketing-policy-review" class="space-y-4">
        <h2 class="text-lg font-semibold">
          {if @live_action == :edit,
            do: gettext("Review changes"),
            else: gettext("Review and enable")}
        </h2>
        <p>
          {gettext("Audience: %{segment} · %{scope}",
            segment:
              Enum.find_value(@segments, gettext("Not selected"), fn s ->
                s.id == @draft["segment_id"] && s.name
              end),
            scope: scope_label(@draft["scope"])
          )}
        </p>
        <p>
          {gettext("Reward branch: %{branch}",
            branch:
              Enum.find_value(@branches, gettext("Not selected"), fn b ->
                b.id == @draft["reward_branch_id"] && b.name
              end)
          )}
        </p>
        <p>
          {gettext("Initial audience: %{mode}", mode: initial_mode_label(@draft["initial_mode"]))}
        </p>
        <p>
          {gettext(
            "A preview is required before the first activation. Save the draft, run the preview, then enable the policy on its page."
          )}
        </p>
        <div class="flex gap-2">
          <button type="button" phx-click="back" class="staff-button staff-button-outline">{gettext(
            "Back"
          )}</button>
          <button
            id="marketing-save"
            type="button"
            phx-click="save"
            class="staff-button staff-button-primary"
          >{if @live_action ==
                 :edit,
               do: gettext("Save changes"),
               else: gettext("Save draft and continue")}</button>
        </div>
      </div>
    </section>
    """
  end

  def scope_label(:branches), do: gettext("Selected branches")
  def scope_label(:franchise), do: gettext("Entire network")
  def scope_label("branches"), do: scope_label(:branches)
  def scope_label("franchise"), do: scope_label(:franchise)
  def scope_label(_), do: gettext("Not selected")

  def initial_mode_label(:future_only), do: gettext("Future participants only")
  def initial_mode_label(:all_current), do: gettext("All current audience")
  def initial_mode_label("future_only"), do: initial_mode_label(:future_only)
  def initial_mode_label("all_current"), do: initial_mode_label(:all_current)
  def initial_mode_label(_), do: gettext("Not selected")
end
