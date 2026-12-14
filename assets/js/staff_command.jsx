import React, { useLayoutEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { XIcon } from "lucide-react";
import {
  Command, CommandEmpty, CommandGroup, CommandInput, CommandItem, CommandList, CommandShortcut,
} from "./shadcn/ui/command";

function StaffCommand({ dialog, groups, confirmedQuery, requestSearch }) {
  const source = dialog.querySelector("#command-query-source");
  const [query, setQuery] = useState(() => source.value);
  const inputRef = useRef(null);

  useLayoutEffect(() => {
    inputRef.current.focus();
    inputRef.current.select();
  }, []);

  function search(text) {
    setQuery(text);
    source.value = text;
    requestSearch(text);
  }

  return (
    <Command shouldFilter={false} label={dialog.getAttribute("aria-label")} className="bg-base-100 text-base-content">
      <div className="flex items-center gap-1">
        <div className="min-w-0 flex-1">
          <CommandInput ref={inputRef} value={query} onValueChange={search} placeholder={source.placeholder} />
        </div>
        <button type="button" className="staff-button staff-icon-button staff-button-ghost" data-command-close aria-label={dialog.dataset.close}>
          <XIcon className="size-4" />
        </button>
      </div>
      <CommandList label={dialog.getAttribute("aria-label")} aria-busy={query !== confirmedQuery}>
        {confirmedQuery === query && groups.length === 0 && <CommandEmpty>{dialog.dataset.empty}</CommandEmpty>}
        {confirmedQuery === query && groups.map(group => (
          <CommandGroup key={group.id} value={group.id} heading={group.label}>
            {group.items.map(item => (
              <CommandItem asChild key={item.id} value={item.id} onSelect={() => item.link.click()} className="cursor-pointer">
                <a
                  data-command-result={item.id}
                  href={item.link.getAttribute("href")}
                  tabIndex={-1}
                  onClickCapture={event => {
                    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) event.stopPropagation();
                    else event.preventDefault();
                  }}
                  className="flex min-w-0 flex-1 items-center gap-2"
                >
                  {item.icon && <span aria-hidden="true" ref={el => { if (el) el.replaceChildren(item.icon.cloneNode(true)); }} />}
                  <span className="truncate">{item.label}</span>
                  {item.hint && <CommandShortcut className="truncate tracking-normal">{item.hint}</CommandShortcut>}
                </a>
              </CommandItem>
            ))}
          </CommandGroup>
        ))}
      </CommandList>
    </Command>
  );
}

export function mountCommand(dialog, requestSearch) {
  const root = createRoot(dialog.querySelector("#command-widget"));

  function update() {
    const source = dialog.querySelector("#command-fallback");
    const groups = Array.from(source.querySelectorAll("[data-command-group]"), group => ({
      id: group.dataset.commandGroup,
      label: group.dataset.label,
      items: Array.from(group.querySelectorAll("[data-command-item]"), link => ({
        id: link.dataset.commandItem,
        label: link.querySelector("[data-label]").textContent,
        hint: link.querySelector("[data-hint]")?.textContent,
        icon: link.querySelector("svg"),
        link,
      })),
    }));
    root.render(<StaffCommand dialog={dialog} groups={groups} requestSearch={requestSearch} confirmedQuery={source.querySelector("[data-query]").dataset.query} />);
  }

  update();
  return { update, unmount: () => root.unmount() };
}
