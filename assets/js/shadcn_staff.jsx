import React, { useEffect } from "react";
import { createRoot } from "react-dom/client";

export async function mountCalendar(element, props, isCurrent) {
  const { StaffCalendar } = await import("./shadcn/staff_calendar");
  if (!isCurrent() || !element.isConnected || !element.closest("dialog")?.open) return null;
  const root = createRoot(element);
  root.render(<StaffCalendar {...props} />);
  return () => root.unmount();
}

export async function mountToaster(element) {
  const { Toaster, useToastManager } = await import("./shadcn/ui/toast");
  if (!element.isConnected) return null;
  const root = createRoot(element);

  return new Promise((resolve) => {
    function FlashBridge() {
      const { add } = useToastManager();
      useEffect(() => {
        resolve({ add, unmount: () => root.unmount() });
      }, [add]);
      return null;
    }

    root.render(<Toaster><FlashBridge /></Toaster>);
  });
}
