import { StaffActionDropdown, StaffProfileDropdown } from "./staff_action_menu";
import "phoenix_html";
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";
import { hooks as colocatedHooks } from "phoenix-colocated/delivest";
import topbar from "../vendor/topbar";
import Sortable from "sortablejs";
import { LocationMap } from "./hooks/location_map";
import { ZoneMap } from "./hooks/zone_map";
import { Alarm, ring } from "./hooks/alarm";
import { KitchenScreen } from "./hooks/kitchen_screen";
import { WorkspaceFullscreen } from "./hooks/workspace_fullscreen";
import { PosSaleRecovery } from "./hooks/pos_sale_recovery";
import { PickupBoard } from "./hooks/pickup_board";
import { CourierMap } from "./hooks/courier_map";
import { CourierLocation } from "./hooks/courier_location";
import { CouriersMap } from "./hooks/couriers_map";
import { CopyLink } from "./hooks/copy_link";
import { HeaderScroll } from "./hooks/header_scroll";
import { FoundationDialog } from "./hooks/foundation_dialog";
import { FoundationColumns } from "./hooks/foundation_columns";
import { FoundationDirty } from "./hooks/foundation_dirty";
import { ShadcnCombobox, StaffBranchCombobox, StaffSelectCombobox } from "./hooks/shadcn_combobox";
import { StaffDirtyGuard } from "./hooks/staff_dirty_guard";
import { StaffSelect } from "./hooks/staff_select";
import { StaffCalendar, StaffToast } from "./hooks/shadcn_staff";
import { StaffSheet } from "./hooks/staff_sheet";
import { StaffFilterHistory } from "./hooks/staff_filter_history";
import { ActiveSectionNav } from "./hooks/active_section_nav";
import { AnalyticsChart } from "./hooks/analytics_chart";
import { DashboardGrid } from "./hooks/dashboard_grid";
import { ThemeToggle } from "./hooks/theme_toggle";

let Uploaders = {};

Uploaders.S3 = function (entries, onViewError) {
  entries.forEach((entry) => {
    let { url } = entry.meta;
    let xhr = new XMLHttpRequest();

    onViewError(() => xhr.abort());

    xhr.open("PUT", url, true);

    xhr.onload = () => {
      if (xhr.status === 200) {
        entry.progress(100);
      } else {
        entry.error();
      }
    };

    xhr.onerror = () => {
      entry.error();
    };

    xhr.upload.addEventListener("progress", (event) => {
      if (event.lengthComputable) {
        let percent = Math.round((event.loaded / event.total) * 100);
        if (percent < 100) {
          entry.progress(percent);
        }
      }
    });

    xhr.send(entry.file);
  });
};

export const SortableCategories = {
  mounted() {
    let hook = this;
    let listEl = this.el;

    new Sortable(listEl, {
      animation: 150,
      handle: ".drag-handle",
      ghostClass: "bg-base-200",
      onEnd(evt) {
        let draggedId = evt.item.dataset.id;

        let prevNode = evt.item.previousElementSibling;
        let nextNode = evt.item.nextElementSibling;

        let aboveOrder = prevNode ? parseFloat(prevNode.dataset.order) : null;
        let belowOrder = nextNode ? parseFloat(nextNode.dataset.order) : null;

        hook.pushEvent("reorder_category", {
          id: draggedId,
          above_order: aboveOrder,
          below_order: belowOrder,
        });
      },
    });
  },
};

export const SortableStocks = {
  mounted() {
    let hook = this;
    let listEl = this.el;

    new Sortable(listEl, {
      animation: 150,
      handle: ".drag-handle",
      ghostClass: "bg-base-200",
      onEnd(evt) {
        let draggedId = evt.item.dataset.id;

        let prevNode = evt.item.previousElementSibling;
        let nextNode = evt.item.nextElementSibling;

        let aboveOrder = prevNode ? parseFloat(prevNode.dataset.order) : null;
        let belowOrder = nextNode ? parseFloat(nextNode.dataset.order) : null;

        hook.pushEvent("reorder_stock", {
          id: draggedId,
          above_order: aboveOrder,
          below_order: belowOrder,
        });
      },
    });
  },
};

export const SortableProducts = {
  mounted() {
    let hook = this;
    let listEl = this.el;

    new Sortable(listEl, {
      animation: 150,
      handle: ".drag-handle",
      ghostClass: "bg-base-200",
      onEnd(evt) {
        let draggedId = evt.item.dataset.id;

        let prevNode = evt.item.previousElementSibling;
        let nextNode = evt.item.nextElementSibling;

        let aboveOrder = prevNode ? parseFloat(prevNode.dataset.order) : null;
        let belowOrder = nextNode ? parseFloat(nextNode.dataset.order) : null;

        hook.pushEvent("reorder_product", {
          id: draggedId,
          above_order: aboveOrder,
          below_order: belowOrder,
        });
      },
    });
  },
};

export const SortableZones = {
  mounted() {
    const hook = this;
    new Sortable(this.el, {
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
};

const SortablePrintLayout = {
  mounted() {
    this.sortables = new Map();
    const hook = this;
    this.rowSortable = new Sortable(this.el, {
      animation: 150,
      draggable: ".print-row",
      handle: ".row-handle",
      ghostClass: "bg-blue-100",
      onEnd() {
        hook.pushEvent("layout_reorder_rows", {
          rows: [...hook.el.querySelectorAll(":scope > .print-row")].map((row) => row.dataset.row),
        });
      },
    });
    this.attach();
  },
  updated() {
    this.attach();
  },
  attach() {
    for (const [element, sortable] of this.sortables) {
      if (!this.el.contains(element)) {
        sortable.destroy();
        this.sortables.delete(element);
      }
    }

    for (const column of this.el.querySelectorAll(".print-column")) {
      if (this.sortables.has(column)) continue;
      const hook = this;
      this.sortables.set(
        column,
        new Sortable(column, {
          group: "print-layout",
          animation: 150,
          draggable: ".print-block",
          ghostClass: "bg-blue-100",
          onEnd() {
            hook.pushEvent("layout_reorder", {
              rows: [...hook.el.querySelectorAll(".print-row")].map((row) =>
                [...row.querySelectorAll(".print-column")].map((col) =>
                  [...col.querySelectorAll(":scope > .print-block")].map((block) => block.dataset.id),
                ),
              ),
            });
          },
        }),
      );
    }
  },
  destroyed() {
    this.rowSortable?.destroy();
    for (const sortable of this.sortables.values()) sortable.destroy();
    this.sortables.clear();
  },
};

const PrintingPdf = {
  mounted() {
    this.handleEvent("printing_pdf", ({ base64, filename }) => {
      const bytes = Uint8Array.from(atob(base64), (char) => char.charCodeAt(0));
      const url = URL.createObjectURL(new Blob([bytes], { type: "application/pdf" }));
      const link = document.createElement("a");
      link.href = url;
      link.target = "_blank";
      link.rel = "noopener";
      link.download = filename;
      document.body.appendChild(link);
      link.click();
      link.remove();
      setTimeout(() => URL.revokeObjectURL(url), 60000);
    });
  },
};

const BulkPaste = {
  mounted() {
    this.el.addEventListener("paste", (event) => {
      const cell = event.target.closest("[data-row][data-column]");
      const text = event.clipboardData?.getData("text/plain") || "";
      if (!cell || !/[\t\n]/.test(text.trim())) return;

      event.preventDefault();
      this.pushEvent("paste", {
        row: cell.dataset.row,
        column: cell.dataset.column,
        text,
      });
    });
  },
};

const csrfToken = document
  .querySelector("meta[name='csrf-token']")
  .getAttribute("content");
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  dom: {
    onBeforeElUpdated(from, to) {
      if (from.id === "dashboard-grid" || from.classList.contains("grid-stack-item")) {
        if (from.hasAttribute("style")) to.setAttribute("style", from.getAttribute("style"));
        for (const name of from.classList) {
          if (name.startsWith("ui-") || name.startsWith("gridstack-") || name.startsWith("gs-") ||
              name === "dashboard-grid-compact" || name === "dashboard-grid-mobile" ||
              name === "dashboard-grid-ready") to.classList.add(name);
        }
        if (from.classList.contains("grid-stack-item")) {
          for (const handle of from.querySelectorAll(":scope > .ui-resizable-handle")) {
            if (!to.querySelector(`:scope > .${handle.classList[1]}`)) to.appendChild(handle.cloneNode(true));
          }
        }
      }
    },
  },
  params: { _csrf_token: csrfToken },
  uploaders: Uploaders,
  hooks: {
    ...colocatedHooks,
    ThemeToggle,
    SortableCategories,
    SortableStocks,
    SortableProducts,
    SortableZones,
    SortablePrintLayout,
    PrintingPdf,
    BulkPaste,
    LocationMap,
    ZoneMap,
    Alarm,
    KitchenScreen,
    WorkspaceFullscreen,
    PosSaleRecovery,
    PickupBoard,
    CourierMap,
    CourierLocation,
    CouriersMap,
    CopyLink,
    HeaderScroll,
    ActiveSectionNav,
    AnalyticsChart,
    DashboardGrid,
    FoundationDialog,
    FoundationColumns,
    FoundationDirty,
    ShadcnCombobox,
    StaffBranchCombobox,
    StaffSelectCombobox,
    StaffDirtyGuard,
    StaffSheet,
    StaffSelect,
    StaffProfileDropdown,
    StaffActionDropdown,
    StaffCalendar,
    StaffToast,
    StaffFilterHistory,
  },
});

const root = document.documentElement;

if ("serviceWorker" in navigator && location.pathname.startsWith("/staff")) {
  navigator.serviceWorker.register("/staff/sw.js", { scope: "/staff/" }).catch(() => {});
}

const staffDesktop = () => window.matchMedia("(min-width: 720px)").matches;

function syncSidebarToggle() {
  const desktop = staffDesktop();
  if (desktop) root.removeAttribute("data-sidebar-open");
  const sheetOpen = !desktop && root.hasAttribute("data-sidebar-open");
  const iconRail = desktop && root.hasAttribute("data-sidebar-collapsed");
  const expanded = desktop ? !iconRail : sheetOpen;
  const sidebar = document.getElementById("main-sidebar");
  if (sidebar) {
    if (sheetOpen) {
      sidebar.setAttribute("role", "dialog");
      sidebar.setAttribute("aria-modal", "true");
    } else {
      sidebar.removeAttribute("role");
      sidebar.removeAttribute("aria-modal");
    }
    sidebar.querySelectorAll('summary[data-sidebar="menu-button"]').forEach((trigger) => {
      if (iconRail) trigger.setAttribute("aria-expanded", "false");
      else trigger.removeAttribute("aria-expanded");
    });
  }
  document.querySelectorAll("#staff-header, .staff-shell-content").forEach((element) => {
    element.inert = sheetOpen;
  });
  document.querySelectorAll("[data-sidebar-toggle]").forEach((button) => {
    const label = expanded ? button.dataset.collapseLabel : button.dataset.expandLabel;
    button.setAttribute("aria-expanded", String(expanded));
    button.setAttribute("aria-label", label);
    button.title = label;
  });
}

function focusVisibleSidebarToggle(active) {
  if (!active?.closest("#main-sidebar, #staff-header-sidebar-controls")) return;
  if (active.getClientRects().length) return;
  const button = [...document.querySelectorAll("[data-sidebar-toggle]")]
    .find((toggle) => toggle.getClientRects().length);
  button?.focus({ preventScroll: true });
}

const sidebarFocusKey = "staff:sidebar-return-focus";
let pendingSidebarFocus = sessionStorage.getItem(sidebarFocusKey) === "1";
function restoreSidebarFocus() {
  if (!pendingSidebarFocus) return;
  requestAnimationFrame(() => {
    const button = document.getElementById("header-sidebar-toggle");
    if (button?.getClientRects().length) button.focus({ preventScroll: true });
    pendingSidebarFocus = false;
    sessionStorage.removeItem(sidebarFocusKey);
  });
}

function setDesktopSidebarCollapsed(collapsed) {
  root.toggleAttribute("data-sidebar-collapsed", collapsed);
  localStorage.setItem("sidebar_collapsed", collapsed);
}

window.addEventListener("sidebar:toggle", () => {
  const focused = document.activeElement;
  if (staffDesktop()) {
    setDesktopSidebarCollapsed(!root.hasAttribute("data-sidebar-collapsed"));
  } else {
    const open = root.toggleAttribute("data-sidebar-open");
    syncSidebarToggle();
    document.getElementById(open ? "sidebar-home" : "header-sidebar-toggle")
      ?.focus({ preventScroll: true });
  }
  syncSidebarToggle();
  focusVisibleSidebarToggle(focused);
});

window.addEventListener("sidebar:toggle-collapse", () => {
  const focused = document.activeElement;
  setDesktopSidebarCollapsed(!root.hasAttribute("data-sidebar-collapsed"));
  syncSidebarToggle();
  focusVisibleSidebarToggle(focused);
});

window.addEventListener("sidebar:toggle-open", () => {
  const focused = document.activeElement;
  root.toggleAttribute("data-sidebar-open");
  syncSidebarToggle();
  focusVisibleSidebarToggle(focused);
  if (!root.hasAttribute("data-sidebar-open"))
    document.getElementById("header-sidebar-toggle")?.focus({ preventScroll: true });
});

document.addEventListener("click", (event) => {
  document.querySelectorAll("details[data-toolbar-dropdown][open]").forEach((dropdown) => {
    if (!dropdown.contains(event.target) || event.target.closest("a[href]")) dropdown.open = false;
  });
  const groupTrigger = event.target.closest('#main-sidebar details > summary[data-sidebar="menu-button"]');
  if (groupTrigger && staffDesktop() && root.hasAttribute("data-sidebar-collapsed")) {
    event.preventDefault();
    setDesktopSidebarCollapsed(false);
    groupTrigger.parentElement.open = true;
    syncSidebarToggle();
  }
  if (!staffDesktop() && root.hasAttribute("data-sidebar-open") &&
      event.target.closest("#main-sidebar a")) {
    pendingSidebarFocus = true;
    sessionStorage.setItem(sidebarFocusKey, "1");
    const focused = document.activeElement;
    root.removeAttribute("data-sidebar-open");
    syncSidebarToggle();
    focusVisibleSidebarToggle(focused);
    document.getElementById("header-sidebar-toggle")?.focus({ preventScroll: true });
  }
});

document.addEventListener("delivest:show-intake", (event) => event.target.showModal());
document.addEventListener("delivest:close-intake", (event) => event.target.close());

document.addEventListener("keydown", (event) => {
  if (event.defaultPrevented) return;
  if (event.key === "Tab" && !staffDesktop() && root.hasAttribute("data-sidebar-open") &&
      !document.querySelector("dialog[open]")) {
    const focusable = [...document.querySelectorAll(
      "#main-sidebar :is(a[href], button:not(:disabled), summary, input:not(:disabled))"
    )].filter((node) => node.getClientRects().length);
    const edge = event.shiftKey ? focusable[0] : focusable.at(-1);
    if (edge && document.activeElement === edge) {
      event.preventDefault();
      (event.shiftKey ? focusable.at(-1) : focusable[0]).focus();
    }
  }
  if (event.key === "Escape") {
    if (event.target.closest(".staff-calendar-popup")) return;
    const intakeClose = document.querySelector("#intake-dialog[open] #intake-close");
    if (intakeClose) {
      event.preventDefault();
      intakeClose.click();
      return;
    }
    const toolbarDropdown = event.target.closest("details[data-toolbar-dropdown][open]");
    if (toolbarDropdown) {
      event.preventDefault();
      toolbarDropdown.open = false;
      toolbarDropdown.querySelector("summary")?.focus({ preventScroll: true });
      return;
    }
    if (event.target.closest("#command-palette") ||
        document.querySelector("#command-palette")?.getClientRects().length) return;
    if (root.hasAttribute("data-sidebar-open")) {
      const focused = document.activeElement;
      root.removeAttribute("data-sidebar-open");
      syncSidebarToggle();
      focusVisibleSidebarToggle(focused);
      document.getElementById("header-sidebar-toggle")?.focus({ preventScroll: true });
    }
  }
});

window.addEventListener("resize", syncSidebarToggle);
window.addEventListener("phx:page-loading-start", (event) => {
  if (["redirect", "patch"].includes(event.detail?.kind)) {
    root.removeAttribute("data-sidebar-open");
    document.querySelector("[data-profile-menu]:popover-open")?.hidePopover();
    syncSidebarToggle();
  }
});
window.addEventListener("phx:page-loading-stop", () => {
  syncSidebarToggle();
  restoreSidebarFocus();
});
if (document.readyState === "loading")
  document.addEventListener("DOMContentLoaded", () => {
    syncSidebarToggle();
    restoreSidebarFocus();
  });
else {
  syncSidebarToggle();
  restoreSidebarFocus();
}

topbar.config({ barColors: { 0: "#29d" }, shadowColor: "rgba(0, 0, 0, .3)" });
window.addEventListener("phx:page-loading-start", (_info) => topbar.show(300));
window.addEventListener("phx:page-loading-stop", (_info) => topbar.hide());
window.addEventListener("phx:kitchen:ready", () => ring([660, 880, 1320]));
window.addEventListener("phx:force_staff_logout", (e) => {
  let csrfToken = document
    .querySelector("meta[name='csrf-token']")
    .getAttribute("content");
  fetch("/staff/auth/log_out", {
    method: "DELETE",
    headers: {
      "X-CSRF-Token": csrfToken,
      "Content-Type": "application/json",
    },
  }).then(() => {
    window.location.href = "/staff/auth/login";
  });
});
liveSocket.connect();

window.liveSocket = liveSocket;

if (process.env.NODE_ENV === "development") {
  window.addEventListener(
    "phx:live_reload:attached",
    ({ detail: reloader }) => {
      reloader.enableServerLogs();

      let keyDown;
      window.addEventListener("keydown", (e) => (keyDown = e.key));
      window.addEventListener("keyup", (_e) => (keyDown = null));
      window.addEventListener(
        "click",
        (e) => {
          if (keyDown === "c") {
            e.preventDefault();
            e.stopImmediatePropagation();
            reloader.openEditorAtCaller(e.target);
          } else if (keyDown === "d") {
            e.preventDefault();
            e.stopImmediatePropagation();
            reloader.openEditorAtDef(e.target);
          }
        },
        true,
      );

      window.liveReloader = reloader;
    },
  );
}

// The browser owns modal focus and background inertness for LiveView dialogs.
document.addEventListener("staff:open-dialog", ({ target }) => {
  if (!target.open) target.showModal();
});

document.addEventListener("cancel", (event) => {
  const action = event.target.querySelector?.("[data-staff-dialog-cancel]");
  if (!action || action.closest("dialog") !== event.target) return;
  event.preventDefault();
  action.click();
}, true);
