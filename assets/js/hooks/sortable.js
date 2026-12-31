// Keep the event contracts at the boundary while each hook owns its Sortable instance.
export function sortableHooks(SortableClass) {
  function orderedList(event, moveEvent) {
    return {
      mounted() {
        const hook = this;
        if (moveEvent) {
          this.onMoveKeydown = (keyboardEvent) => {
            if (keyboardEvent.key !== "ArrowUp" && keyboardEvent.key !== "ArrowDown") return;
            const handle = keyboardEvent.target.closest?.(".drag-handle[data-move-event]");
            if (!handle || !this.el.contains(handle) || handle.dataset.moveEvent !== moveEvent) return;
            const row = handle.closest("tr[data-id]");
            if (!row || row.parentElement !== this.el) return;
            keyboardEvent.preventDefault();
            this.pushEvent(moveEvent, {
              id: row.dataset.id,
              direction: keyboardEvent.key === "ArrowUp" ? "up" : "down",
            });
          };
          this.el.addEventListener("keydown", this.onMoveKeydown);
        }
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
        if (this.onMoveKeydown) this.el.removeEventListener("keydown", this.onMoveKeydown);
        this.onMoveKeydown = null;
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
    SortableCategories: orderedList("reorder_category", "move_category"),
    SortableStocks: orderedList("reorder_stock"),
    SortableProducts: orderedList("reorder_product", "move_product"),
    SortableZones: zones,
  };
}
