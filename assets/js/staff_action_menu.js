const triggerSelector = ':is([data-slot="dropdown-menu-trigger"], [data-profile-trigger])[aria-controls]';
const actionSelector = "a[href], button:not([disabled])";
const itemSelector = `${actionSelector}, summary`;

function menuItems(menu) {
  const toolbar = menu.closest("details");
  return [...menu.querySelectorAll(itemSelector)].filter((item) =>
    item.getClientRects().length && (item.matches("summary") || item.closest("details") === toolbar));
}

function triggerFor(menu) {
  return document.querySelector(`${triggerSelector}[aria-controls="${CSS.escape(menu.id)}"]`);
}

function setOpen(menu, open) {
  if (menu.hasAttribute("popover")) {
    if (open) menu.showPopover();
    else if (menu.matches(":popover-open")) menu.hidePopover();
  } else {
    menu.closest("details").open = open;
  }
}

function decorate(menu) {
  const root = document.documentElement;
  const theme = root.dataset.themeSource === "system" ? "system" : root.dataset.theme;
  menuItems(menu).forEach((item) => {
    if (item.matches("[data-phx-theme]")) {
      item.setAttribute("role", "menuitemradio");
      item.setAttribute("aria-checked", String(item.dataset.phxTheme === theme));
    } else if (item.matches("#orders-sound-toggle, #header-push-toggle")) {
      item.setAttribute("role", "menuitemcheckbox");
      item.setAttribute("aria-checked", String(item.getAttribute("aria-pressed") === "true" || item.dataset.state === "on"));
    } else {
      item.setAttribute("role", "menuitem");
    }
    item.setAttribute("tabindex", "-1");
    item.dataset.slot = "dropdown-menu-item";
  });
}

document.addEventListener("toggle", (event) => {
  const menu = event.target.matches?.("[data-action-menu]") ? event.target :
    event.target.matches?.("details[data-toolbar-dropdown]") ?
      event.target.querySelector("[data-action-menu]") : null;
  if (!menu) return;

  const open = event.newState === "open" || event.target.open === true;
  const trigger = triggerFor(menu);
  trigger?.setAttribute("aria-expanded", String(open));
  if (open) {
    decorate(menu);
    if (!menu.contains(document.activeElement)) menuItems(menu)[0]?.focus({ preventScroll: true });
  }
}, true);

document.addEventListener("keydown", (event) => {
  if (event.defaultPrevented) return;
  const trigger = event.target.closest(triggerSelector);
  const menu = event.target.closest("[data-action-menu]") ||
    (trigger && document.getElementById(trigger.getAttribute("aria-controls")));
  if (!menu) return;

  const disclosure = event.target.closest("details[open]");
  const nested = disclosure && disclosure !== menu.closest("details");

  if (event.key === "Escape" && menu.contains(event.target)) {
    event.preventDefault();
    if (nested) {
      disclosure.open = false;
      disclosure.querySelector("summary")?.focus({ preventScroll: true });
    } else {
      setOpen(menu, false);
      triggerFor(menu)?.focus({ preventScroll: true });
    }
    return;
  }

  if (nested && !event.target.matches("summary")) return;

  const direction = { ArrowDown: 1, ArrowUp: -1 }[event.key];
  if (!direction && !["Home", "End"].includes(event.key)) return;

  event.preventDefault();
  if (trigger) setOpen(menu, true);
  decorate(menu);
  const items = menuItems(menu);
  if (!items.length) return;
  const current = items.indexOf(document.activeElement);
  const index = event.key === "Home" ? 0 : event.key === "End" ? items.length - 1 :
    current === -1 ? (direction === 1 ? 0 : items.length - 1) :
      (current + direction + items.length) % items.length;
  items[index].focus({ preventScroll: true });
});

document.addEventListener("click", (event) => {
  const item = event.target.closest(actionSelector);
  const menu = item?.closest("[data-action-menu]");
  if (!menu || menu.hasAttribute("data-profile-menu") || item.closest("details") !== menu.closest("details")) return;
  setOpen(menu, false);
  triggerFor(menu)?.focus({ preventScroll: true });
});

document.addEventListener("focusin", (event) => {
  const selector = "details[data-toolbar-dropdown][open] [data-action-menu], [data-action-menu]:popover-open";
  for (const menu of document.querySelectorAll(selector)) {
    if (!menu.contains(event.target) && event.target !== triggerFor(menu)) setOpen(menu, false);
  }
});

// Menus containing forms retain the native disclosure so that Tab can enter their controls.
export const StaffActionDropdown = {
  mounted() {
    this.trigger = triggerFor(this.el);
    if (!this.trigger) return;
    this.isSimple = () => this.el.childElementCount > 0 &&
      [...this.el.children].every(child => child.matches("a[href], button[type=button]") &&
        !child.querySelector("[id], [phx-hook], input, select, textarea, button, a, [tabindex]"));
    this.closeMenu = (reason) => {
      this.request?.abort();
      this.request = null;
      this.trigger.setAttribute("aria-expanded", "false");
      this.trigger.setAttribute("aria-controls", this.el.id);
      if (reason === "escape-key" || reason === "item-press") this.trigger.focus({ preventScroll: true });
      const instance = this.instance;
      this.instance = null;
      if (instance) queueMicrotask(() => instance.unmount());
    };
    this.activate = async event => {
      if (!this.isSimple() || this.unavailable || event.defaultPrevented) return;
      if (event.type === "keydown" && !["ArrowDown", "ArrowUp"].includes(event.key)) return;
      event.preventDefault();
      if (this.request || this.instance) {
        this.closeMenu();
        return;
      }
      const request = new AbortController();
      this.request = request;
      const cancel = event => {
        if (event.type === "pointerdown" || event.key === "Escape") this.closeMenu();
      };
      document.addEventListener("pointerdown", cancel, { capture: true, signal: request.signal });
      document.addEventListener("keydown", cancel, { signal: request.signal });
      try {
        const { mountActionMenu } = await import(this.el.dataset.module);
        if (!this.el.isConnected || this.request !== request || !this.isSimple()) return;
        this.trigger.setAttribute("aria-expanded", "true");
        this.trigger.setAttribute("aria-controls", this.el.id + "-popup");
        this.instance = mountActionMenu({
          trigger: this.trigger, source: this.el, focusLast: event.key === "ArrowUp",
          onClose: this.closeMenu,
        });
      } catch {
        if (this.el.isConnected && this.request === request) {
          this.unavailable = true;
          setOpen(this.el, true);
        }
      } finally {
        request.abort();
        if (this.request === request) this.request = null;
      }
    };
    this.trigger.addEventListener("click", this.activate);
    this.trigger.addEventListener("keydown", this.activate);
  },

  updated() {
    if (!this.instance) return;
    if (this.isSimple()) {
      this.trigger.setAttribute("aria-controls", this.el.id + "-popup");
      this.instance.render();
    } else {
      this.closeMenu();
    }
  },

  destroyed() {
    this.closeMenu?.();
    this.trigger?.removeEventListener("click", this.activate);
    this.trigger?.removeEventListener("keydown", this.activate);
  },
};

export const StaffProfileDropdown = {
  mounted() {
    this.trigger = triggerFor(this.el);
    this.onToggle = async () => {
      this.stopPositioning?.();
      this.stopPositioning = null;
      if (!this.el.matches(":popover-open")) return;
      decorate(this.el);
      try {
        const { positionStaffMenu } = await import(this.el.dataset.module);
        if (this.el.isConnected && this.el.matches(":popover-open") && !this.stopPositioning) {
          this.stopPositioning = positionStaffMenu(this.trigger, this.el, "profile");
        }
      } catch {
        // The native popover retains its CSS placement.
      }
    };
    this.observer = new MutationObserver(() => decorate(this.el));
    this.observer.observe(this.el, { attributes: true, subtree: true, attributeFilter: ["aria-pressed", "data-state"] });
    this.observer.observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme", "data-theme-source"] });
    this.el.addEventListener("toggle", this.onToggle);
  },
  updated() { decorate(this.el); },
  destroyed() {
    this.observer.disconnect();
    this.el.removeEventListener("toggle", this.onToggle);
    this.stopPositioning?.();
  },
};
