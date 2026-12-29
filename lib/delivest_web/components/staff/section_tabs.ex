defmodule DelivestWeb.Staff.SectionTabs do
  use DelivestWeb, :html

  attr :id, :string, required: true
  attr :label, :string, required: true

  slot :panel do
    attr :key, :string, required: true
    attr :label, :string, required: true
    attr :errors, :boolean
  end

  def section_tabs(assigns) do
    ~H"""
    <div class="staff-section-container">
      <div id={@id} phx-hook="StaffSectionTabs" class="staff-section-tabs" data-section-tabs>
        <div :if={length(@panel) > 1} role="tablist" aria-label={@label} class="staff-section-tablist">
          <button
            :for={{panel, index} <- Enum.with_index(@panel)}
            id={"#{@id}-tab-#{panel.key}"}
            type="button"
            role="tab"
            data-section-key={panel.key}
            aria-controls={"#{@id}-panel-#{panel.key}"}
            aria-selected={to_string(index == 0)}
            data-server-errors={to_string(panel[:errors] || false)}
            tabindex={if(index == 0, do: "0", else: "-1")}
            class="staff-section-tab"
          >
            {panel.label}
            <span class="staff-section-error-badge" aria-label={gettext("Error")}>!</span>
          </button>
        </div>
        <div :if={@panel == []} class="staff-section-empty">{gettext("No sections available")}</div>
        <section
          :for={{panel, index} <- Enum.with_index(@panel)}
          id={"#{@id}-panel-#{panel.key}"}
          role={if(length(@panel) > 1, do: "tabpanel")}
          aria-labelledby={if(length(@panel) > 1, do: "#{@id}-tab-#{panel.key}")}
          data-section-panel={panel.key}
          tabindex="0"
          hidden={index != 0}
          class="staff-section-panel"
        >
          {render_slot(panel)}
        </section>
      </div>
    </div>
    """
  end
end
