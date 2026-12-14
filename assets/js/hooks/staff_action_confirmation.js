const actionAttributes = /^(href|target|type|form|formaction|formmethod|data-(?:method|to|confirm)|phx-(?:click|target|value-.+))$/;

function actionSignature(control) {
  return JSON.stringify(control.getAttributeNames().filter(key => actionAttributes.test(key))
    .sort().map(key => [key, control.getAttribute(key)]));
}

// Keep the original LiveView, form or Phoenix link as the only executor.
export function bindStaffActionConfirmation(hook) {
  const scope = hook.el.closest(".foundation-shell");
  const confirmButton = hook.dialog.querySelector("[data-dialog-confirm]");
  const cancelButton = hook.dismissButton();

  let moduleRequest;
  let mountConfirmation;
  const preload = () => {
    if (!moduleRequest) {
      moduleRequest = hook.loadConfirmModule().then(module => {
        mountConfirmation = module.mountConfirmation;
      }).catch(() => { moduleRequest = null; });
    }
  };
  const onIntent = event => {
    if (event.target.closest?.("[data-confirm]")) preload();
  };

  const close = () => {
    hook.promptRequest = null;
    hook.confirmation?.unmount();
    hook.confirmation = null;
    if (hook.dialog.open) hook.dialog.close();
    if (hook.opener?.isConnected && document.activeElement === document.body) {
      hook.opener.focus({ preventScroll: true });
    }
  };

  const confirm = () => {
    const request = hook.promptRequest;
    if (!request) return;
    close();
    const { control, click, signature, message, url } = request;
    if (!control.isConnected || control.matches(":disabled, [aria-disabled=true]") ||
      location.href !== url || actionSignature(control) !== signature) return;
    // phoenix_html handles data-method and modifier keys on the replayed click.
    // The prompt has already supplied confirmation for this exact control.
    control.removeAttribute("data-confirm");
    try {
      control.dispatchEvent(new MouseEvent("click", click));
    } finally {
      if (!control.hasAttribute("data-confirm")) control.setAttribute("data-confirm", message);
    }
  };

  const capture = event => {
    const control = event.target.closest?.("[data-confirm]");
    const message = control?.getAttribute("data-confirm");
    if (event.defaultPrevented || !message || !scope.contains(control) || event.button !== 0) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    if (hook.promptRequest || control.matches(":disabled, [aria-disabled=true]")) return;
    hook.dialog.querySelector("p").textContent = message;
    hook.promptRequest = {
      control, message, signature: actionSignature(control), url: location.href,
      click: { bubbles: true, cancelable: true, composed: true, view: window,
        ctrlKey: event.ctrlKey, metaKey: event.metaKey, shiftKey: event.shiftKey, altKey: event.altKey },
    };
    // Choose once: a pending import must never replace a focused, open prompt.
    preload();
    hook.syncDialog(mountConfirmation);
  };

  const onNavigation = event => {
    if (hook.promptRequest && ["patch", "redirect"].includes(event.detail?.kind)) close();
  };
  scope.addEventListener("pointerover", onIntent);
  scope.addEventListener("focusin", onIntent);
  document.addEventListener("click", capture, true);
  window.addEventListener("phx:page-loading-start", onNavigation);
  cancelButton.addEventListener("click", close);
  confirmButton.addEventListener("click", confirm);
  return () => {
    scope.removeEventListener("pointerover", onIntent);
    scope.removeEventListener("focusin", onIntent);
    document.removeEventListener("click", capture, true);
    window.removeEventListener("phx:page-loading-start", onNavigation);
    cancelButton.removeEventListener("click", close);
    confirmButton.removeEventListener("click", confirm);
    hook.promptRequest = null;
  };
}
