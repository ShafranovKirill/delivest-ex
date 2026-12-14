import Sortable from "sortablejs";

// Keep the event contracts at the boundary while each hook owns its Sortable instance.
export function sortableHooks(SortableClass = Sortable) {
  function orderedList(event) {
    return {
      mounted() {
        const hook = this;
        this.sortable = new SortableClass(this.el, {
          animation: 150,
          handle: ".drag-handle",
          ghostClass: "bg-base-200",
          onEnd({ item }) {
            hook.pushEvent(event, {
              id: item.dataset.id,
              above_order: item.previousElementSibling ? parseFloat(item.previousElementSibling.dataset.order) : null,
              below_order: item.nextElementSibling ? parseFloat(item.nextElementSibling.dataset.order) : null,
            });
          },
        });
      },
      destroyed() {
        this.sortable?.destroy();
        this.sortable = null;
      },
    };
  }

  const zones = {
    mounted() {
      const hook = this;
      this.sortable = new SortableClass(this.el, {
        animation: 150,
        handle: ".drag-handle",
        ghostClass: "bg-base-200",
        onEnd() {
          hook.pushEvent("reorder_zones", {
            ids: [...hook.el.querySelectorAll("[data-id]")].map((item) => item.dataset.id),
          });
        },
      });
    },
    destroyed() {
      this.sortable?.destroy();
      this.sortable = null;
    },
  };

  return {
    SortableCategories: orderedList("reorder_category"),
    SortableStocks: orderedList("reorder_stock"),
    SortableProducts: orderedList("reorder_product"),
    SortableZones: zones,
  };
}

export const { SortableCategories, SortableStocks, SortableProducts, SortableZones } = sortableHooks();
