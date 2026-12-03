import React from "react";
import { createRoot } from "react-dom/client";
import {
  Combobox,
  ComboboxContent,
  ComboboxEmpty,
  ComboboxInput,
  ComboboxItem,
  ComboboxList,
} from "./shadcn/ui/combobox";

const items = ["Classic pizza", "Mushroom soup", "Orange juice"];

function GalleryCombobox({ value, onSelect }) {
  return (
    <Combobox items={items} value={value} onValueChange={onSelect}>
      <ComboboxInput aria-label="Select a fixture product" placeholder="Select a fixture product" />
      <ComboboxContent>
        <ComboboxEmpty>No products found.</ComboboxEmpty>
        <ComboboxList>
          {(item) => <ComboboxItem key={item} value={item}>{item}</ComboboxItem>}
        </ComboboxList>
      </ComboboxContent>
    </Combobox>
  );
}

export function mountCombobox(element, onSelect, value) {
  const root = createRoot(element);
  const render = (nextValue) => root.render(<GalleryCombobox value={nextValue} onSelect={onSelect} />);
  render(value);
  return { render, unmount: () => root.unmount() };
}
