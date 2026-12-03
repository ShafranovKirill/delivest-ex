import React from "react";
import { autoUpdate, computePosition, flip, offset, shift, size } from "@floating-ui/dom";
import { createRoot } from "react-dom/client";
import { DropdownMenu, DropdownMenuContent, DropdownMenuItem } from "./shadcn/ui/dropdown-menu";

function ActionMenu({ trigger, source, onClose, focusLast }) {
  const actions = [...source.children];
  return (
    <DropdownMenu defaultOpen modal={false} onOpenChange={(open, details) => {
      if (open) return;
      if (trigger.contains(details.event.target) || trigger.contains(details.event.relatedTarget)) {
        details.cancel();
        return;
      }
      onClose(details.reason);
    }}>
      <DropdownMenuContent
        id={source.id + "-popup"}
        aria-label={trigger.getAttribute("aria-label") || trigger.textContent.trim()}
        anchor={trigger}
        container={source.closest(":fullscreen, dialog[open]") || source.closest(".foundation-shell")}
        align="end"
        className="staff-row-dropdown w-48"
        onKeyDownCapture={event => {
          if (event.key === "Tab") {
            // Continue native tab navigation at the external, server-rendered trigger.
            event.stopPropagation();
            trigger.focus({ preventScroll: true });
            onClose("tab");
          }
        }}
        finalFocus={false}
        ref={node => {
          if (node && !node.contains(document.activeElement)) {
            const items = node.querySelectorAll('[role="menuitem"]:not([aria-disabled="true"])');
            items[focusLast ? items.length - 1 : 0]?.focus({ preventScroll: true });
          }
        }}
      >
        {actions.map((action, index) => {
          const label = action.textContent.trim();
          const link = action.matches("a[href]");
          const destructive = action.matches(".staff-menu-destructive, .text-error");
          return (
            <DropdownMenuItem
              key={action.id || index}
              render={link ? <a href={action.href} target={action.target || undefined} rel={action.rel || undefined} /> : <button type="button" />}
              nativeButton={!link}
              label={label}
              data-action-id={action.id || undefined}
              aria-label={action.getAttribute("aria-label") || undefined}
              aria-current={action.getAttribute("aria-current") || undefined}
              disabled={action.disabled}
              variant={destructive ? "destructive" : "default"}
              className={action.hasAttribute("aria-current") ? "staff-dropdown-item bg-primary text-primary-content" : "staff-dropdown-item"}
              onClick={event => {
                if (link && (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey)) return;
                event.preventDefault();
                if (action.isConnected && !action.disabled) action.click();
                onClose("item-press");
              }}
            >
              <span className="contents" ref={node => {
                if (node) node.replaceChildren(...Array.from(action.childNodes, child => child.cloneNode(true)));
              }} />
            </DropdownMenuItem>
          );
        })}
      </DropdownMenuContent>
    </DropdownMenu>
  );
}

// React owns the portal. Phoenix owns the real links, permissions and command bindings.
export function mountActionMenu(props) {
  const root = createRoot(document.createElement("div"));
  const render = () => root.render(<ActionMenu {...props} />);
  render();
  return { render, unmount: () => root.unmount() };
}


export function positionStaffMenu(trigger, popup, kind) {
  let active = true;
  const stop = autoUpdate(trigger, popup, async () => {
    const profile = kind === "profile";
    const desktopProfile = profile && matchMedia("(min-width: 720px)").matches;
    const placement = profile ? (desktopProfile ? "right-end" : "top-start") : "bottom-start";
    const { x, y } = await computePosition(trigger, popup, {
      strategy: "fixed",
      placement,
      middleware: [
        offset(profile ? 8 : 6), flip({ padding: 8 }), shift({ padding: 8 }),
        size({ padding: 8, apply({ availableHeight, availableWidth, rects }) {
          if (!active) return;
          const width = profile ? (desktopProfile ? 280 : rects.reference.width) : 320;
          popup.style.width = Math.min(width, availableWidth) + "px";
          popup.style.maxHeight = Math.max(0, availableHeight) + "px";
        } }),
      ],
    });
    if (active) Object.assign(popup.style, { left: x + "px", top: y + "px", bottom: "auto" });
  });
  return () => { active = false; stop(); };
}
