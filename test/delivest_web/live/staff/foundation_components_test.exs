defmodule DelivestWeb.Staff.FoundationComponentsTest do
  use ExUnit.Case, async: true
  import Phoenix.LiveViewTest
  alias DelivestWeb.Staff.FoundationComponents
  alias DelivestWeb.Staff.ReportPeriodFields
  alias DelivestWeb.CoreComponents

  test "shared table chooser includes named columns and keeps service actions outside its controls" do
    html =
      render_component(&CoreComponents.table/1,
        id: "sample",
        rows: [%{id: "one", name: "One", status: "Ready"}],
        variant: :foundation,
        col: [
          %{key: "name", label: "Name", inner_block: fn _, row -> row.name end},
          %{key: "status", label: "Status", inner_block: fn _, row -> row.status end},
          %{key: "actions", label: "Actions", inner_block: fn _, _ -> "Details" end}
        ],
        action: [%{inner_block: fn _, _ -> "Edit" end}]
      )
      |> LazyHTML.from_fragment()

    assert LazyHTML.query(
             html,
             ".staff-table-column-actions details[data-toolbar-dropdown] > summary .sr-only"
           )
           |> Enum.any?()

    assert LazyHTML.query(
             html,
             ".staff-table-column-actions details.staff-columns-disclosure > summary"
           )
           |> Enum.any?()

    assert LazyHTML.query(
             html,
             ".staff-table-column-actions #sample-columns input[data-column='name']"
           )
           |> Enum.count() == 1

    assert LazyHTML.query(
             html,
             ".staff-table-column-actions #sample-columns input[data-column='status']"
           )
           |> Enum.count() == 1

    refute LazyHTML.query(html, ".staff-table-column-actions input[data-column='actions']")
           |> Enum.any?()

    assert LazyHTML.query(html, "#sample-table th[data-column='actions']") |> Enum.any?()
    assert LazyHTML.query(html, "#sample-table td:last-child") |> Enum.any?()

    opted_out =
      render_component(&CoreComponents.table/1,
        id: "opted-out",
        rows: [],
        show_column_chooser: false,
        col: [
          %{key: "name", label: "Name", inner_block: fn _, _ -> "" end},
          %{key: "status", label: "Status", inner_block: fn _, _ -> "" end}
        ]
      )
      |> LazyHTML.from_fragment()

    refute LazyHTML.query(opted_out, ".staff-table-column-actions") |> Enum.any?()
  end

  test "table with only secondary columns starts with one visible" do
    html =
      render_component(&CoreComponents.table/1,
        id: "secondary",
        rows: [],
        col: [
          %{key: "first", label: "First", secondary: true, inner_block: fn _, _ -> "" end},
          %{key: "second", label: "Second", secondary: true, inner_block: fn _, _ -> "" end}
        ]
      )
      |> LazyHTML.from_fragment()

    assert LazyHTML.query(html, "#secondary-columns input[data-column='first'][checked]")
           |> Enum.count() == 1

    assert LazyHTML.query(html, "#secondary-columns input[data-column='second']:not([checked])")
           |> Enum.count() == 1
  end

  test "explicit button variant removes conflicting legacy class tokens" do
    document =
      render_component(&CoreComponents.button/1,
        variant: "danger",
        class: ["staff-button-sm", "staff-button-ghost"],
        inner_block: [%{inner_block: fn _, _ -> "Remove" end}]
      )
      |> LazyHTML.from_fragment()

    assert LazyHTML.query(document, "button.staff-button-danger.staff-button-sm") |> Enum.any?()
    refute LazyHTML.query(document, "button.staff-button-ghost") |> Enum.any?()
  end

  test "report period controls keep separate flat and nested names with stable IDs" do
    flat =
      render_component(&ReportPeriodFields.preset_period_fields/1,
        id: "flat-period",
        name: "period",
        value: "custom",
        options: [{"Custom", "custom"}],
        from_name: "from",
        to_name: "to",
        from_value: "2026-12-01",
        to_value: "2026-12-29",
        calendar_id: "flat-calendar"
      )
      |> LazyHTML.from_fragment()

    nested =
      render_component(&ReportPeriodFields.preset_period_fields/1,
        id: "nested-period",
        name: "period[period]",
        value: "custom",
        options: [{"Custom", "custom"}],
        from_name: "period[from]",
        to_name: "period[to]",
        from_value: "2026-12-02",
        to_value: "2026-12-30",
        calendar_id: "nested-calendar"
      )
      |> LazyHTML.from_fragment()

    assert LazyHTML.query(flat, "#flat-calendar-from[name='from'][value='2026-12-01']")
           |> Enum.any?()

    assert LazyHTML.query(flat, "#flat-calendar-to[name='to'][value='2026-12-29']")
           |> Enum.any?()

    assert LazyHTML.query(nested, "#nested-calendar-from[name='period[from]']") |> Enum.any?()
    assert LazyHTML.query(nested, "#nested-calendar-to[name='period[to]']") |> Enum.any?()
    refute LazyHTML.query(flat, "#nested-calendar-from") |> Enum.any?()
    refute LazyHTML.query(nested, "#flat-calendar-from") |> Enum.any?()
  end

  test "settings row exposes one linked label and a description without a save live region" do
    document =
      render_component(&FoundationComponents.setting_row/1,
        id: "sample-row",
        label: "Sample value",
        description: "Only an example",
        control_id: "sample-input",
        status: [%{inner_block: fn _, _ -> "Available" end}],
        control: [
          %{
            inner_block: fn _, described_by ->
              Phoenix.HTML.raw(~s(<input id="sample-input" aria-describedby="#{described_by}">))
            end
          }
        ]
      )
      |> LazyHTML.from_fragment()

    assert LazyHTML.query(document, "#sample-row label[for='sample-input']") |> Enum.any?()

    assert LazyHTML.query(
             document,
             "#sample-input[aria-describedby='sample-row-description sample-row-status']"
           )
           |> Enum.any?()

    assert LazyHTML.query(document, "#sample-row-status") |> Enum.any?()

    refute LazyHTML.query(document, "#sample-row [role='status']") |> Enum.any?()
  end

  test "pagination displays a valid legacy page size alongside the new choices" do
    html =
      render_component(&DelivestWeb.CoreComponents.pagination/1,
        meta: %Flop.Meta{page_size: 10, current_page: 1, total_pages: 2, total_count: 15},
        path_fn: fn _ -> "/staff/products" end
      )

    assert html =~ ~s(<option value="10" selected>10</option>)
    assert html =~ ~s(<option value="20">20</option>)
    assert html =~ ~s(<option value="50">50</option>)
    assert html =~ ~s(<option value="100">100</option>)
  end

  test "short complete results omit footer while unknown totals keep next navigation" do
    short =
      render_component(&DelivestWeb.CoreComponents.pagination/1,
        meta: %Flop.Meta{page_size: 20, current_page: 1, total_pages: 1, total_count: 15},
        path_fn: fn _ -> "/staff/items" end
      )

    refute short =~ ~s(data-slot="pagination")

    cursor =
      render_component(&DelivestWeb.CoreComponents.pagination/1,
        meta: %Flop.Meta{page_size: 20, current_page: 1, total_pages: nil, total_count: nil},
        has_next: true,
        path_fn: fn %{"page" => page} -> "/staff/items?page=#{page}" end
      )

    assert cursor =~ ~s(data-slot="pagination")
    assert cursor =~ ~s(href="/staff/items?page=2")
  end

  test "thirty results at size fifty retain selector without arrows" do
    html =
      render_component(&DelivestWeb.CoreComponents.pagination/1,
        meta: %Flop.Meta{page_size: 50, current_page: 1, total_pages: 1, total_count: 30},
        path_fn: fn _ -> "/staff/items" end
      )

    assert html =~ ~s(data-slot="pagination")
    assert html =~ ~s(<option value="50" selected>50</option>)
    refute html =~ ~s(data-slot="pagination-nav")
  end

  test "shared footer keeps page links and the page size form ID" do
    document =
      render_component(&FoundationComponents.pagination_footer/1,
        id: "payments-footer",
        page_size_id: "payments-page-size",
        count_label: "42 payments",
        page: %{page_size: 20, page: 2, pages: 3, total: 42},
        path_fn: fn %{"page" => page} -> "/payments?status=paid&page=#{page}" end
      )
      |> LazyHTML.from_fragment()

    assert document
           |> LazyHTML.query("#payments-page-size option[value='20'][selected]")
           |> LazyHTML.to_tree()
           |> Enum.any?()

    assert document
           |> LazyHTML.query("a[href='/payments?status=paid&page=1']")
           |> LazyHTML.to_tree()
           |> Enum.any?()

    assert document
           |> LazyHTML.query("a[href='/payments?status=paid&page=3']")
           |> LazyHTML.to_tree()
           |> Enum.any?()
  end

  test "shared form actions preserve submit and cancel behavior" do
    document =
      render_component(&FoundationComponents.editor_actions/1,
        id: "staff-actions",
        navigate: "/staff",
        save_action: "edit"
      )
      |> LazyHTML.from_fragment()

    assert document
           |> LazyHTML.query("#staff-actions a[href='/staff'][data-phx-link='redirect']")
           |> LazyHTML.to_tree()
           |> Enum.any?()

    assert document
           |> LazyHTML.query(
             "#staff-actions button[type='submit'][data-staff-save='edit'][phx-disable-with]"
           )
           |> LazyHTML.to_tree()
           |> Enum.any?()
  end

  test "state notices expose loading and error semantics" do
    loading =
      render_component(&FoundationComponents.state_notice/1,
        id: "loading",
        kind: :loading,
        title: "Loading"
      )

    error =
      render_component(&FoundationComponents.state_notice/1,
        id: "error",
        kind: :error,
        title: "Failed"
      )

    assert loading
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#loading[role='status'] [data-slot='skeleton'][aria-hidden='true']")
           |> LazyHTML.to_tree()
           |> Enum.any?()

    assert error
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#error[role='alert']")
           |> LazyHTML.to_tree()
           |> Enum.any?()
  end

  test "event controls accept a LiveComponent target" do
    filter =
      render_component(&FoundationComponents.filter_bar/1,
        id: "target-filter",
        reset_path: "/staff/foundation-gallery",
        target: "#owner"
      )

    assert filter =~ ~s(phx-target="#owner")

    dialog =
      render_component(&FoundationComponents.confirm_dialog/1,
        id: "target-dialog",
        title: "Confirm",
        message: "Continue?",
        action: "Continue",
        target: "#owner"
      )

    buttons = LazyHTML.from_fragment(dialog)

    for marker <- ["data-dialog-dismiss", "data-dialog-confirm"] do
      assert LazyHTML.query(buttons, "button[#{marker}][phx-target='#owner']") |> Enum.any?()
    end
  end

  test "money, phone and address fields keep domain presentation while using form fields" do
    types = %{price: :integer, phone: :string, address: :string}

    changeset =
      {%{}, types}
      |> Ecto.Changeset.cast(
        %{"price" => 12_345, "phone" => "+79991234567", "address" => "Main Street"},
        Map.keys(types)
      )

    form = Phoenix.Component.to_form(changeset, as: :fixture)

    money =
      render_component(&FoundationComponents.domain_field/1,
        field: form[:price],
        label: "Price",
        kind: :money
      )
      |> LazyHTML.from_fragment()

    assert money
           |> LazyHTML.query("input[inputmode='decimal'][value='123,45']")
           |> LazyHTML.to_tree()
           |> Enum.any?()

    phone =
      render_component(&FoundationComponents.domain_field/1,
        field: form[:phone],
        label: "Phone",
        kind: :phone
      )
      |> LazyHTML.from_fragment()

    assert phone |> LazyHTML.query("input[type='tel']") |> LazyHTML.to_tree() |> Enum.any?()

    address =
      render_component(&FoundationComponents.domain_field/1,
        field: form[:address],
        label: "Address",
        kind: :address
      )
      |> LazyHTML.from_fragment()

    assert address
           |> LazyHTML.query("input[autocomplete='street-address']")
           |> LazyHTML.to_tree()
           |> Enum.any?()
  end

  test "branch address adapter delegates established location fields without external calls" do
    changeset =
      DelivestWeb.Staff.BranchLive.BranchForm.changeset(
        %DelivestWeb.Staff.BranchLive.BranchForm{},
        %{"city" => "Tyumen", "address" => "Main Street"}
      )

    form = Phoenix.Component.to_form(changeset, as: :branch_form)

    document =
      render_component(&FoundationComponents.address_field/1, form: form, map: false)
      |> LazyHTML.from_fragment()

    assert document
           |> LazyHTML.query("input[name='branch_form[city]']")
           |> LazyHTML.to_tree()
           |> Enum.any?()

    assert document
           |> LazyHTML.query("input[name='branch_form[address]']")
           |> LazyHTML.to_tree()
           |> Enum.any?()
  end

  test "schedule editor adapter accepts branch working hours" do
    html =
      render_component(&FoundationComponents.schedule_editor/1,
        id: "fixture-hours",
        working_hours: %{"monday" => %{"open" => "09:00", "close" => "18:00", "enabled" => true}}
      )

    document = LazyHTML.from_fragment(html)

    assert document
           |> LazyHTML.query(
             "input[name='branch_form[working_hours][monday][open]'][value='09:00']"
           )
           |> LazyHTML.to_tree()
           |> Enum.any?()
  end

  test "error summaries stay hidden until a changeset is validated or submitted" do
    changeset =
      {%{}, %{name: :string}}
      |> Ecto.Changeset.cast(%{}, [:name])
      |> Ecto.Changeset.validate_required([:name])

    assert changeset.errors != []
    assert FoundationComponents.changeset_errors(changeset) == %{}

    for action <- [:validate, :insert] do
      errors = changeset |> Map.put(:action, action) |> FoundationComponents.changeset_errors()
      assert is_binary(errors["name"])
      assert errors["name"] != ""
    end
  end
end
