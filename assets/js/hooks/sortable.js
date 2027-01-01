// Keep the event contracts at the boundary while each hook owns its Sortable instance.
export function sortableHooks(SortableClass) {
  function rowIds(hook) {
    return [...hook.el.querySelectorAll(":scope > [data-id]")].map((row) => row.dataset.id);
  }

  function keyboardMove(hook, moveEvent, captureOrder = false) {
    if (!moveEvent) return;
    hook.onMoveKeydown = (keyboardEvent) => {
      if (keyboardEvent.key !== "ArrowUp" && keyboardEvent.key !== "ArrowDown") return;
      const handle = keyboardEvent.target.closest?.(".drag-handle[data-move-event]");
      if (!handle || !hook.el.contains(handle) || handle.dataset.moveEvent !== moveEvent) return;
      const row = handle.closest("tr[data-id]");
      if (!row || row.parentElement !== hook.el) return;
      keyboardEvent.preventDefault();
      hook.pushEvent(moveEvent, {
        id: row.dataset.id,
        ...(captureOrder ? { expected: rowIds(hook) } : {}),
        direction: keyboardEvent.key === "ArrowUp" ? "up" : "down",
      });
    };
    hook.el.addEventListener("keydown", hook.onMoveKeydown);
  }

  function cleanup(hook) {
    if (hook.onMoveKeydown) hook.el.removeEventListener("keydown", hook.onMoveKeydown);
    hook.onMoveKeydown = null;
    hook.sortable?.destroy();
    hook.sortable = null;
  }

  function restoreDom(hook, item, oldIndex) {
    if (item && Number.isInteger(oldIndex) && item.parentElement === hook.el) {
      hook.el.removeChild(item);
      hook.el.insertBefore(item, hook.el.children[oldIndex] || null);
    }
  }

  function orderedList(event, moveEvent) {
    return {
      mounted() {
        const hook = this;
        keyboardMove(this, moveEvent);
        this.sortable = new SortableClass(this.el, {
          animation: 150,
          handle: ".drag-handle",
          ghostClass: "bg-base-200",
          onEnd({ item, oldIndex, newIndex }) {
            if (Number.isInteger(oldIndex) && oldIndex === newIndex) return;
            const payload = {
              id: item.dataset.id,
              above_id: item.previousElementSibling?.dataset.id ?? null,
              below_id: item.nextElementSibling?.dataset.id ?? null,
              above_order: item.previousElementSibling ? parseFloat(item.previousElementSibling.dataset.order) : null,
              below_order: item.nextElementSibling ? parseFloat(item.nextElementSibling.dataset.order) : null,
            };
            restoreDom(hook, item, oldIndex);
            hook.pushEvent(event, payload);
          },
        });
      },
      destroyed() { cleanup(this); },
    };
  }

  function orderedArray(event, moveEvent, captureOrder = false) {
    return {
      mounted() {
        const hook = this;
        let initialOrder;
        keyboardMove(this, moveEvent, captureOrder);
        this.sortable = new SortableClass(this.el, {
          animation: 150,
          handle: ".drag-handle",
          ghostClass: "bg-base-200",
          // Touch fallback adds a duplicate row before onStart.
          onChoose() {
            if (captureOrder) initialOrder = rowIds(hook);
          },
          onEnd({ item, oldIndex, newIndex } = {}) {
            const expected = initialOrder;
            initialOrder = undefined;
            if (Number.isInteger(oldIndex) && oldIndex === newIndex) return;
            const ids = rowIds(hook);
            // LiveView owns the DOM; put it back before waiting for the server response.
            restoreDom(hook, item, oldIndex);
            hook.pushEvent(event, expected ? { ids, expected } : { ids });
          },
        });
      },
      destroyed() { cleanup(this); },
    };
  }

  return {
    SortableCategories: orderedList("reorder_category", "move_category"),
    SortableStocks: orderedList("reorder_stock", "move_stock"),
    SortableProducts: orderedList("reorder_product", "move_product"),
    SortableZones: orderedArray("reorder_zones", "move_zone"),
    SortablePopular: orderedArray("reorder_popular", "move", true),
  };
}
