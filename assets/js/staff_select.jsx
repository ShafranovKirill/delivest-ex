import React, { useLayoutEffect } from "react";
import { createRoot } from "react-dom/client";
import { Select, SelectContent, SelectGroup, SelectItem, SelectLabel, SelectTrigger, SelectValue } from "./shadcn/ui/select";

function optionRow(option) {
  if (option.hidden) return null;
  return <SelectItem key={option.index} value={option.value} disabled={option.matches(":disabled")}>
    {option.label}
  </SelectItem>;
}

function StaffSelectField({ select, host }) {
  useLayoutEffect(() => {
    const originalTabIndex = select.getAttribute("tabindex");
    const originalHidden = select.getAttribute("aria-hidden");
    if (document.activeElement === select) host.querySelector("button")?.focus({ preventScroll: true });
    select.setAttribute("tabindex", "-1");
    select.setAttribute("aria-hidden", "true");
    host.setAttribute("data-ready", "");
    return () => {
      for (const [key, value] of [["tabindex", originalTabIndex], ["aria-hidden", originalHidden]]) {
        if (value === null) select.removeAttribute(key);
        else select.setAttribute(key, value);
      }
      host.removeAttribute("data-ready");
    };
  });

  function selectValue(value) {
    if (value === null || select.value === value || select.matches(":disabled")) return;
    select.value = value;
    select.dispatchEvent(new Event("change", { bubbles: true }));
  }

  return <Select value={select.value} onValueChange={selectValue} disabled={select.matches(":disabled")} modal={false}>
    <SelectTrigger
      id={select.id + "-trigger"}
      className={select.className}
      aria-label={select.getAttribute("aria-label") || select.labels?.[0]?.textContent.trim() || select.name}
      aria-labelledby={select.getAttribute("aria-labelledby") || undefined}
      aria-describedby={select.getAttribute("aria-describedby") || undefined}
      aria-invalid={select.getAttribute("aria-invalid") || undefined}
      aria-required={select.required || undefined}
    >
      <SelectValue>{select.selectedOptions[0]?.label}</SelectValue>
    </SelectTrigger>
    <SelectContent container={host} align="start" alignItemWithTrigger={false}>
      {Array.from(select.children).filter(node => !node.hidden).map((node, index) => node.tagName === "OPTGROUP"
        ? <SelectGroup key={index}><SelectLabel>{node.label}</SelectLabel>{Array.from(node.children, optionRow)}</SelectGroup>
        : node.tagName === "OPTION" ? optionRow(node) : null)}
    </SelectContent>
  </Select>;
}

export function mountSelect(host, select) {
  const root = createRoot(host);
  const render = () => root.render(<StaffSelectField host={host} select={select} />);
  render();
  return { render, unmount: () => root.unmount() };
}
