defmodule DelivestWeb.Staff.LocalNavigation do
  use DelivestWeb, :html

  alias DelivestWeb.Staff.SubsectionNavigation

  attr :staff, :map, required: true
  attr :branch, :any, default: nil
  attr :navigation_branch, :any, default: nil
  attr :scope_branch, :any, default: nil
  attr :return_source, :string, default: nil
  attr :current_page, :any, default: nil
  attr :current_path, :string, default: nil
  attr :id_prefix, :string, default: ""
  attr :items_override, :any, default: nil
  attr :group_id, :any, default: nil
  attr :capability_revision, :integer, default: 0
  attr :prepared_entries, :any, default: nil
  attr :entries_override, :any, default: nil

  def local_navigation(assigns) do
    entries = assigns.entries_override || DelivestWeb.StaffNav.local_navigation_entries(assigns)

    assigns = assign(assigns, entries: entries)

    ~H"""
    <div data-capability-revision={@capability_revision}>
      <SubsectionNavigation.subsection_navigation
        :if={@entries != []}
        id={"#{@id_prefix}staff-section-navigation#{if @group_id, do: "-#{@group_id}"}"}
        label={gettext("Page sections")}
        entries={@entries}
        sidebar={@id_prefix == "sidebar-"}
      />
    </div>
    """
  end
end
