import React from "react";
import { createRoot } from "react-dom/client";
import { flushSync } from "react-dom";
import {
  AlertDialog, AlertDialogAction, AlertDialogCancel, AlertDialogContent, AlertDialogDescription,
  AlertDialogFooter, AlertDialogHeader, AlertDialogTitle,
} from "./shadcn/ui/alert-dialog";

export function mountConfirmation(host, dialog, opener) {
  const container = host.querySelector("[data-confirm-root]");
  const root = createRoot(container);
  const dismiss = () => {
    if (host.dataset.pending !== "true") dialog.querySelector("[data-dialog-dismiss]").click();
  };
  const cancelRef = React.createRef();

  const render = () => {
    const cancelButton = dialog.querySelector("[data-dialog-dismiss]");
    const confirmButton = dialog.querySelector("[data-dialog-confirm]");
    root.render(
      <AlertDialog open onOpenChange={(open) => { if (!open) dismiss(); }}>
        <AlertDialogContent
          container={container}
          onBackdropClick={host.dataset.backdropDismiss === "true" ? dismiss : undefined}
          role={dialog.getAttribute("role")}
          initialFocus={cancelRef}
          finalFocus={() => opener?.isConnected ? opener : false}
          className="max-h-[calc(100dvh-2rem)] overflow-y-auto bg-base-100 text-base-content"
        >
          <AlertDialogHeader>
            <AlertDialogTitle>{dialog.querySelector("h2").textContent}</AlertDialogTitle>
            <AlertDialogDescription className="whitespace-pre-line">{dialog.querySelector("p").textContent}</AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel ref={cancelRef}>{cancelButton.textContent.trim()}</AlertDialogCancel>
            <AlertDialogAction
              type="button"
              variant={host.dataset.danger === "true" ? "destructive" : "default"}
              disabled={confirmButton.disabled}
              onClick={() => confirmButton.click()}
            >
              {confirmButton.textContent.trim()}
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    );
  };
  flushSync(render);
  // LiveView disables and relabels the authoritative button while its event is in flight.
  const observer = new MutationObserver(render);
  observer.observe(dialog.querySelector("[data-dialog-confirm]"), {
    attributes: true, attributeFilter: ["disabled"], childList: true, characterData: true, subtree: true,
  });
  return { render, unmount() { observer.disconnect(); root.unmount(); } };
}
