export const StaffFilterHistory = {
  mounted() {
    this.restore = ({detail}) => {
      if (!detail.pop || !detail.patch || !this.el.closest(":is(.staff-stage-two, .staff-stage-three, .staff-stage-four)")) return;

      // LiveView preserves an actively edited input during a patch. For Back
      // and Forward the URL is the source of truth, even while it has focus.
      const input = this.el.querySelector("[data-filter-query]");
      input.value = new URL(detail.href).searchParams.get(input.name) ?? "";
      this.restoreFilters = true;
    };
    window.addEventListener("phx:navigate", this.restore);
  },
  updated() {
    if (!this.restoreFilters) return;

    const filters = JSON.parse(this.el.dataset.historyFilters);
    for (const [name, value] of Object.entries(filters)) {
      const field = this.el.elements.namedItem(name);
      if (field instanceof HTMLSelectElement || field?.type === "date") field.value = value ?? "";
    }
    this.restoreFilters = false;
  },
  destroyed() {
    window.removeEventListener("phx:navigate", this.restore);
  },
};
