/* Opt-in test observation only; no original client methods are replaced. */
(() => {
  const emit = event => {
    fetch("/_host/regression-event", {
      method: "POST",
      headers: {"Content-Type": "application/json"},
      body: JSON.stringify({page: location.pathname, ...event})
    }).catch(() => {});
  };
  window.addEventListener("error", event => emit({
    type: "error", message: event.message,
    filename: event.filename, line: event.lineno, column: event.colno
  }));
  window.addEventListener("unhandledrejection", event => emit({
    type: "unhandledrejection",
    message: String(event.reason?.stack ?? event.reason)
  }));
  if (window.top !== window) return;
  let previous = "";
  let remaining = 140;
  const timer = setInterval(() => {
    let state;
    try {
      const app = window.__cloudApp;
      const diagnostics = app?.entryDiagnostics?.();
      state = {
        type: "state", app: !!app,
        homeHidden: document.getElementById("home")?.hidden ?? null,
        project: app?.current?.()?.id ?? null,
        entry: diagnostics?.status ?? null,
        initSource: diagnostics?.initSource ?? null,
        editorObjects: diagnostics?.editorInit?.objects ?? null
      };
    } catch (error) {
      state = {type: "state-error", message: String(error.stack ?? error)};
    }
    const key = JSON.stringify(state);
    if (key !== previous) {
      previous = key;
      emit(state);
    }
    if (--remaining === 0) clearInterval(timer);
  }, 500);
})();
