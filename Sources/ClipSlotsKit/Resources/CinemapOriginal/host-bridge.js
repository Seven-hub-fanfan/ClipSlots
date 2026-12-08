/* ClipSlots host adapter. Original rendering and templates remain unchanged. */
(() => {
  const notify = body => window.webkit?.messageHandlers?.cinemap?.postMessage(body);
  const typing = event => event.composedPath().some(target => target?.isContentEditable
    || /^(INPUT|TEXTAREA|SELECT)$/.test(target?.tagName ?? ""));
  // The shipped editor does not cancel Backspace's WebKit history action.
  // Its region controller also exposes selection but no Delete handler.
  // Keep its single-object and mode-specific handlers, and use its own
  // snapshot/erase operations for a region so one Undo restores the group.
  window.addEventListener("keydown", event => {
    const workshop = window.__workshop;
    if (!workshop || !["Delete","Backspace"].includes(event.key)
        || event.metaKey || event.ctrlKey || event.altKey || event.isComposing || typing(event)) return;
    event.preventDefault();
    const region = window.__imm?.region;
    const current = region?.current?.();
    if (!["rect","picks"].includes(current?.kind) || workshop.tool !== "select"
        || workshop.drag || workshop.stroke || workshop.ghost || workshop.paintBusy
        || workshop.bgBusy?.() || window.__shoot?.on || window.__roam?.on
        || window.__interior?.inside || document.body?.dataset.workspace === "paint"
        || /\b(bk-on|crowd-tool-on|crowd-edit-on|in-take)\b/.test(document.body?.className ?? "")) return;
    const selected = region.selection?.() ?? [];
    if (!selected.length || typeof workshop.eraseObj !== "function" || typeof workshop.snapshot !== "function") return;
    event.stopImmediatePropagation();
    if (event.repeat) return;
    const editable = selected.filter(object => !object.dying && !object.locked);
    if (!editable.length) { workshop.lockNote?.(selected[0]); return; }
    workshop.snapshot();
    for (const object of editable) workshop.eraseObj(object, false);
    region.clear();
    workshop.saver?.touch?.();
  }, {capture:true});
  let change = 0;
  let languageRevision = 0;
  let homeLocaleReady;
  const setLanguage = async language => {
    const revision = ++languageRevision;
    // Both original modules publish __localization. Retain the homepage's
    // own setter before the editor module replaces that global reference.
    const homeLocale = await (homeLocaleReady ??= import("/v/8cf146fc4a/app/home/c-n4vf4u2t.js")
      .then(() => window.__localization));
    const locale = await import("/v/8cf146fc4a/app/procgen/shell/locale.js");
    if (revision !== languageRevision) return;
    homeLocale?.setLocale?.(language === "en" ? "en" : "zh");
    await locale.setLocale(language === "en" ? "en" : "zh");
    if (revision !== languageRevision) return;
    // The original locale owns translation and refresh subscriptions, including
    // user-content exclusions. Do not translate arbitrary DOM text here.
    for (const id of ["studio", "ws"]) {
      const frame = document.getElementById(id);
      try { await frame?.contentWindow?.__cmLocale?.setLocale?.(language); } catch {}
    }
  };
  let scheduled;
  let projectOperation;
  const publishNavigation = () => {
    clearTimeout(scheduled);
    const current = window.__cloudApp?.current?.();
    const assets = document.getElementById("assetsPage");
    notify({action:"projectNavigation",project:{
      home: !document.getElementById("home")?.hidden,
      assets: !!assets && !assets.hidden,
      id: current?.id ?? null, name: current?.name ?? null, change,
      ...(projectOperation ? {operation:projectOperation,
        ...(projectOperation.error ? {error:projectOperation.error} : {})} : {})
    }});
  };
  const scheduleNavigation = () => {
    clearTimeout(scheduled);
    scheduled = setTimeout(publishNavigation,0);
  };
  let navigationTask = Promise.resolve();
  let navigating = false;
  const ownSceneRevisions = new Map();
  const retiredStudios = [];
  let studioChangedAt = 0;
  let disposalTimer;
  const disposeRetiredStudios = () => {
    clearTimeout(disposalTimer);
    if (!retiredStudios.length) return;
    const studio = document.getElementById("studio");
    let committed = false;
    try {
      committed = studio?.contentDocument?.readyState === "complete"
        && studio.contentWindow.location.href === studio.src;
    } catch {}
    const current = window.__cloudApp?.current?.();
    const settled = committed && (current
      ? window.__cloudApp?.entryDiagnostics?.()?.status === "interactive"
      : !document.getElementById("home")?.hidden);
    // A return followed immediately by New starts another module import.
    // Keep all outgoing frames alive until that current editor has completed,
    // rather than destroying their shared imports on a fixed timer.
    if (settled && performance.now() - studioChangedAt >= 2000) {
      for (const previous of retiredStudios.splice(0)) previous.remove();
      return;
    }
    disposalTimer = setTimeout(disposeRetiredStudios, 100);
  };
  const activateMenu = async kind => {
    const button = document.querySelector(`[data-menu="${kind}"]`);
    if (!button) return;
    // click() discards an async handler's promise. Keep the original handler
    // awaited so a subsequent world entry cannot race its save/home refresh.
    if (typeof button.onclick === "function") {
      await button.onclick.call(button, new MouseEvent("click", {bubbles:true}));
    } else {
      button.click();
    }
  };
  const navigate = payload => {
    navigationTask = navigationTask.catch(()=>{}).then(async () => {
      navigating = true;
      const app = window.__cloudApp;
      if (!app) return;
      const assetsPage = document.getElementById("assetsPage");
      if (payload.kind === "assets" && assetsPage && !assetsPage.hidden) {
        publishNavigation();
        return;
      }
      if (payload.kind === "project") {
        if (app.current?.()?.id !== payload.id) {
          // The original project menu also dismisses Horizon's template and
          // asset libraries. openProject() alone leaves those panels visible.
          await activateMenu("projects");
          app.closeHomePages?.();
          await app.openProject(payload.id);
        }
      } else if (payload.kind === "home" || payload.kind === "templates") {
        await activateMenu(payload.kind === "templates" ? "templates" : "projects");
        if (payload.kind === "home") app.closeHomePages?.();
      } else {
        if (app.current?.() && await app.leaveProject() === false) return;
        if (payload.kind === "assets") {
          await activateMenu("projects");
          app.closeHomePages?.();
          if (app.showAssets) await app.showAssets();
          else document.getElementById("assetsLink")?.click();
        }
      }
      publishNavigation();
    }).catch(error => {
      notify({action:"projectNavigation",project:{
        home:!document.getElementById("home")?.hidden,
        id:window.__cloudApp?.current?.()?.id ?? null,error:String(error),change:++change
      }});
    }).finally(() => {navigating = false;});
  };
  const projectAction = payload => {
    navigationTask = navigationTask.catch(()=>{}).then(async () => {
      navigating = true;
      const app = window.__cloudApp;
      if (!app) throw new Error("Cinemap 尚未完成加载，请稍后重试。");
      const previous = app.current?.()?.id;
      const stage = value => {
        projectOperation = {kind:payload.kind,stage:value};
        publishNavigation();
      };
      stage("saving");
      if (payload.kind === "rename" && previous === payload.id) {
        if (await app.renameProject(payload.name) === false) throw new Error("项目名称未能保存。");
      } else {
        // leaveProject awaits the original bridge flush and revision commit.
        // Read the mutation revision only after that save has completed.
        if (previous && await app.leaveProject() === false) throw new Error("当前编辑尚未保存，请完成编辑后重试。");
        stage("reading");
        try {
        const readProject = async () => {
          const response = await fetch("/api/scenes?id=" + encodeURIComponent(payload.id));
          const result = await response.json();
          if (!response.ok) throw new Error(result.error ?? "项目读取失败。");
          return result.data;
        };
        const canonical = value => JSON.stringify(value, (_key, item) =>
          item && typeof item === "object" && !Array.isArray(item)
            ? Object.fromEntries(Object.keys(item).sort().map(key => [key, item[key]])) : item);
        const content = row => {
          // The original packer records wall-clock and packing duration here.
          // They do not describe authored world content.
          const {t,ms,...data} = row.data ?? {};
          return canonical({name:row.name,starter:row.starter,
            template:!!row.is_template,data,thumbnail:row.thumbnail});
        };
        const before = payload.kind === "restore" ? null : await readProject();
        const mutate = revision => fetch("/api/scenes", {method:"POST",
          headers:{"Content-Type":"application/json"},
          body:JSON.stringify({action:payload.kind,id:payload.id,revision,name:payload.name})});
        stage("committing");
        let response = await mutate(before?.revision);
        // A final outgoing autosave can commit between the read and mutation.
        // Accept only our acknowledged intervening commits or identical content.
        // A gap containing another writer must still fail.
        if (response.status === 409 && before) {
          const latest = await readProject();
          const own = ownSceneRevisions.get(payload.id);
          const ownCommits = latest.revision > before.revision
            && latest.revision - before.revision <= 64
            && Array.from({length:latest.revision-before.revision},
              (_,index)=>before.revision+index+1).every(revision=>own?.has(revision));
          if (ownCommits || content(latest) === content(before)) response = await mutate(latest.revision);
          else {
            const fields = ["name","starter","is_template","thumbnail"].filter(key =>
              canonical(before[key]) !== canonical(latest[key]));
            for (const key of new Set([...Object.keys(before.data ?? {}),...Object.keys(latest.data ?? {})])) {
              if (!["t","ms"].includes(key) && canonical(before.data?.[key]) !== canonical(latest.data?.[key])) {
                fields.push("data." + key);
              }
            }
            projectOperation.conflict = {beforeRevision:before.revision,latestRevision:latest.revision,fields};
          }
        }
        const result = await response.json();
        if (!response.ok) {
          throw new Error(result.error ?? "项目操作未能保存。");
        }
        await activateMenu("projects");
        app.closeHomePages?.();
        const reopen = payload.kind === "reset" && previous === payload.id ? payload.id
          : previous && (payload.kind !== "delete" || previous !== payload.id) ? previous : null;
        stage("reopening");
        if (reopen) await app.openProject(reopen);
        } catch (error) {
          if (previous && !app.current?.()) await app.openProject(previous);
          throw error;
        }
      }
      projectOperation = {kind:payload.kind,stage:"completed"};
      change++;
      publishNavigation();
    }).catch(error => {
      projectOperation = {...projectOperation,kind:payload.kind,stage:"failed",failedAt:projectOperation?.stage,
        error:String(error),stack:error?.stack};
      notify({action:"projectNavigation",project:{
        home:!document.getElementById("home")?.hidden,
        id:window.__cloudApp?.current?.()?.id ?? null,error:String(error),
        operation:projectOperation,change:++change
      }});
    }).finally(() => {navigating = false;});
  };
  const originalFetch = window.fetch;
  window.fetch = async function(...args) {
    const response = await Reflect.apply(originalFetch,this,args);
    const request = args[0];
    const method = args[1]?.method ?? request?.method ?? "GET";
    if (method.toUpperCase() === "POST" && response.ok
        && new URL(request?.url ?? String(request),location.href).pathname === "/api/scenes") {
      // The local server acknowledges the exact persisted revision in headers.
      // Never parse or replace the original client's gzip request or response.
      const id = response.headers.get("X-ClipSlots-Scene-ID");
      const revision = Number(response.headers.get("X-ClipSlots-Scene-Revision"));
      if (id && Number.isSafeInteger(revision) && revision > 0) {
        const revisions = ownSceneRevisions.get(id) ?? new Set();
        revisions.add(revision);
        while (revisions.size > 64) revisions.delete(revisions.values().next().value);
        ownSceneRevisions.delete(id);
        ownSceneRevisions.set(id,revisions);
        while (ownSceneRevisions.size > 64) ownSceneRevisions.delete(ownSceneRevisions.keys().next().value);
      }
      change++;
      scheduleNavigation();
    }
    return response;
  };
  // WebKit's direct video draw ignores destination alpha for source-in.
  // Restrict this compatibility path to the original orbit preview canvas;
  // its flood-fill mask and all original client bytes remain unchanged.
  if (window.webkit?.messageHandlers?.cinemap) {
    const drawImage = CanvasRenderingContext2D.prototype.drawImage;
    const decodedFrames = new WeakMap();
    CanvasRenderingContext2D.prototype.drawImage = function(source, ...geometry) {
      if (this.globalCompositeOperation === "source-in"
          && this.canvas.classList.contains("hz-orbit")
          && source instanceof HTMLVideoElement
          && source.readyState >= HTMLMediaElement.HAVE_CURRENT_DATA) {
        let frame = decodedFrames.get(source);
        if (!frame) {
          frame = document.createElement("canvas");
          decodedFrames.set(source, frame);
        }
        if (frame.width !== source.videoWidth) frame.width = source.videoWidth;
        if (frame.height !== source.videoHeight) frame.height = source.videoHeight;
        Reflect.apply(drawImage, frame.getContext("2d"), [source, 0, 0]);
        return Reflect.apply(drawImage, this, [frame, ...geometry]);
      }
      return Reflect.apply(drawImage, this, [source, ...geometry]);
    };
  }
  window.ClipSlotsCinemapHost = Object.freeze({
    get navigating() { return navigating; },
    replaceStudio(previous, next) {
      studioChangedAt = performance.now();
      if (previous.src === "about:blank"
          && previous.contentWindow?.location.href === "about:blank") {
        previous.replaceWith(next);
        disposeRetiredStudios();
        return;
      }
      previous.removeAttribute("id");
      previous.hidden = true;
      previous.setAttribute("aria-hidden","true");
      previous.after(next);
      retiredStudios.push(previous);
      // New pages appear immediately; retired frames are released after the
      // currently displayed page has finished its original entry contract.
      disposeRetiredStudios();
    },
    receive(type, payload) {
      if (type === "navigate") navigate(payload);
      if (type === "projectAction") projectAction(payload);
      if (type === "refreshProjectList" && !window.__cloudApp?.current?.()) {
        if (!document.getElementById("home")?.hidden) void activateMenu("projects").catch(() => {});
      }
      if (type === "theme") {
        const theme = payload.dark ? "dark" : "light";
        window.cinemapEmbed?.setTheme?.(theme, "clipslots");
        // The embed API acknowledges the editor theme independently of the
        // Horizon home document. Apply both original theme contracts.
        window.cmHomeTheme?.(theme);
      }
      if (type === "language") {
        setLanguage(payload.language).catch(error => notify({action: "languageError", message: String(error)}));
      }
      if (type === "active") {
        if (payload.active) window.__cloudApp?.pageFocus?.();
        else window.__cloudApp?.pageBlur?.();
        window.dispatchEvent(new CustomEvent("clipslots:active", {detail: payload.active}));
      }
    }
  });
  window.addEventListener("DOMContentLoaded", () => {
    notify({action: "bridgeReady"});
    const html = document.documentElement;
    // Horizon may replace home-page containers after initial mount. Observe
    // their current nodes through the stable body instead of retired elements.
    new MutationObserver(records => {
      if (records.some(record => ["home","workspace","assetsPage"].includes(record.target.id)))
        scheduleNavigation();
    }).observe(document.body,{subtree:true,attributes:true,attributeFilter:["hidden"]});
    window.addEventListener("cinemap:context",scheduleNavigation);
    // DOMContentLoaded precedes the original asynchronous Horizon mount.
    // Use the original marker, then let two compositor frames pass before
    // notifying the native reveal gate.
    let revealed = false;
    const homeMounted = () => {
      if (revealed || html.dataset.homeReady === undefined) return;
      revealed = true;
      homeObserver.disconnect();
      requestAnimationFrame(() => requestAnimationFrame(() => notify({action: "ready"})));
      scheduleNavigation();
    };
    const homeObserver = new MutationObserver(homeMounted);
    homeObserver.observe(html, {attributes: true, attributeFilter: ["data-home-ready"]});
    homeMounted();
    new MutationObserver(() => notify({action: "appearance", dark: html.dataset.cmTheme === "dark"}))
      .observe(html, {attributes: true, attributeFilter: ["data-cm-theme"]});
  }, {once: true});
})();
