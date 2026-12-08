import { H } from "./horizon.js";

const root = document.querySelector("#home"), canvas = document.querySelector("#horizon");
const sentence = document.querySelector("#sentence"), say = document.querySelector("#say");
const edited = document.querySelector("#edited");
const reduced = matchMedia("(prefers-reduced-motion: reduce)").matches;
let track, background, state, chosen, language = "zh-Hans";
const drafts = new Map();
const options = document.querySelector("#project-options");
const t = (zh, en) => language === "en" ? en : zh;
window.homeErrors = [];
window.addEventListener("error", event => window.homeErrors.push(event.message));
window.addEventListener("unhandledrejection", event => window.homeErrors.push(String(event.reason)));
const post = (action, values = {}) => window.webkit?.messageHandlers.projectHome.postMessage({ action, ...values });
const copy = {
  get recentProjects() { return t("最近项目", "Recent projects"); },
  get futureProjects() { return t("新建", "New"); },
  get track() { return t("画布项目轮播", "Canvas projects"); },
  get now() { return t("新建空白画布", "New canvas"); },
  projectLabel: item => item.name, recLabel: () => "", recTitle: () => "",
  action: action => action === "blank" ? t("从空白画布开始", "Start with a blank canvas") : t("接着做", "Continue"),
  live: item => item.kind === "project" ? `${t("接着做", "Continue")} ${item.name}` : t("从空白画布开始", "Start with a blank canvas")
};
function dateLabel(timestamp) {
  const date = new Date(timestamp), hours = (Date.now() - timestamp) / 3600000;
  if (hours < 1) return t("刚刚改过", "Edited just now");
  if (hours < 24) return t(`${Math.floor(hours)} 小时前改过`,
    `Edited ${Math.floor(hours)} ${Math.floor(hours) === 1 ? "hour" : "hours"} ago`);
  return t(`${date.getMonth() + 1}月${date.getDate()}日改过`,
    `Edited ${new Intl.DateTimeFormat("en", { month: "short", day: "numeric" }).format(date)}`);
}
function select(item) {
  const same = chosen?.id === item.id;
  chosen = item;
  edited.textContent = item.kind === "project" ? dateLabel(item.updatedAt) : "";
  updateAction();
  if (same && (drafts.has(item.id) || say.contains(document.activeElement))) return;
  options.hidden = true;
  say.replaceChildren();
  if (item.kind === "project") {
    say.append(document.createTextNode(t("接着做 ", "Continue ")));
    const chip = g("button", "ch-ent home-project-chip", say);
    chip.type = "button";
    chip.setAttribute("aria-expanded", "false");
    chip.setAttribute("aria-controls", "project-options");
    if (item.sheets[0]?.image) re(item.sheets[0].image, "", chip);
    chip.append(document.createTextNode(item.name));
    chip.onclick = () => {
      const open = options.hidden;
      options.replaceChildren();
      for (const project of state.projects) {
        const button = g("button", "home-project-option", options);
        button.type = "button";
        button.textContent = project.name;
        button.disabled = project.id === item.id;
        button.onclick = () => {
          closeProjectOptions();
          track.moveTo(project.id, { glide: true });
        };
      }
      options.hidden = !open;
      chip.setAttribute("aria-expanded", String(open));
      if (open) options.querySelector("button:not(:disabled)")?.focus();
    };
  }
  const input = g("span", "home-empty-name home-prompt-editor", say);
  input.setAttribute("contenteditable", "plaintext-only");
  if (!input.isContentEditable) {
    // Older WebKit still supports the normal editable mode.
    input.contentEditable = "true";
    input.addEventListener("paste", event => {
      const selection = window.getSelection();
      if (!selection?.rangeCount || !input.contains(selection.anchorNode) ||
          !input.contains(selection.focusNode)) return;
      event.preventDefault();
      const range = selection.getRangeAt(0);
      const text = document.createTextNode(event.clipboardData?.getData("text/plain") ?? "");
      range.deleteContents();
      range.insertNode(text);
      range.setStartAfter(text);
      range.collapse(true);
      selection.removeAllRanges();
      selection.addRange(range);
      input.dispatchEvent(new Event("input", { bubbles: true }));
    });
  }
  input.setAttribute("role", "textbox");
  input.setAttribute("aria-multiline", "true");
  input.textContent = drafts.get(item.id) ?? item.suggestion ?? "";
  labelEditor(input);
  input.addEventListener("input", () => {
    drafts.set(item.id, input.innerText);
    if (drafts.size > 64) drafts.delete(drafts.keys().next().value);
  });
  input.addEventListener("keydown", event => {
    if (event.key !== "Enter") return;
    // The carousel also listens for Enter at the window. Leave the IME's
    // default behavior intact, but never let it reach the carousel shortcut.
    event.stopPropagation();
    if (event.shiftKey || event.isComposing || event.keyCode === 229) return;
    event.preventDefault();
    activate();
  });
}
function labelEditor(input) {
  input.setAttribute("aria-label", t("画布提示词", "Canvas prompt"));
  input.dataset.placeholder = chosen?.kind === "project"
    ? t("补充接下来要做的事", "Add what to do next")
    : t("想做点什么？", "What would you like to create?");
}
function updateAction() {
  document.querySelector("#continue").textContent = chosen?.kind === "project"
    ? t("接着做 →", "Continue →") : t("开始创作 →", "Start creating →");
}
function activate() {
  if (!chosen) return;
  const prompt = say.querySelector(".home-prompt-editor")?.innerText?.trim() ?? "";
  if (new TextEncoder().encode(prompt).length > 12_000) {
    window.projectHome.status(t("提示词过长，请缩短后再试。", "The prompt is too long. Shorten it and try again."));
    return;
  }
  if (prompt) post("prompt", { id: chosen.kind === "project" ? chosen.id : "", name: prompt });
  else if (chosen.kind === "project") post("open", { id: chosen.id });
  else post("create", { name: state.defaultName });
}
function closeProjectOptions(restoreFocus = false) {
  options.hidden = true;
  const trigger = say.querySelector(".home-project-chip");
  trigger?.setAttribute("aria-expanded", "false");
  if (restoreFocus) trigger?.focus();
}
document.addEventListener("pointerdown", event => {
  if (!options.hidden && !options.contains(event.target) && !event.target.closest(".home-project-chip")) closeProjectOptions();
});
document.addEventListener("keydown", event => {
  if (event.key === "Escape" && !options.hidden) closeProjectOptions(true);
});
window.projectHome = {
  setState(next) {
    const previous = chosen?.id;
    state = next;
    this.setLanguage(next.language);
    this.setTheme(next.light);
    if (track && track.cells.map(cell => cell.item.id).join("|") === [...next.projects.map(item => item.id).reverse(), "__new__"].join("|")) {
      for (const project of next.projects) {
        const cell = track.cellOf(project.id);
        Object.assign(cell.item, project);
        track.refreshProject(project.id);
      }
      select(track.current);
      track.refreshMonitor();
      return;
    }
    track?.dispose();
    const items = [...next.projects.slice().reverse().map(item => ({ ...item, kind: "project" })), { kind: "now", id: "__new__" }];
    const view = item => ({ kind: item.outputs?.length ? "board" : "empty",
      key: `${item.id}:${JSON.stringify((item.outputs || []).map(output =>
        [output.id, output.type, output.aspect, output.src || "", output.poster || "", output.text || "", output.was || ""]))}`,
      outputs: item.outputs || [] });
    track = new ur({
      root, canvas, sentence, copy, items, reducedMotion: reduced,
      resting: items.find(item => item.id === (previous || next.activeID)) || items[0],
      onCurrent: select, onActivate: activate,
      monitorView: item => ({ now: view(item) }), peekView: view
    });
    document.querySelector("#status").textContent = next.status || "";
  },
  setTheme(light) {
    document.documentElement.className = light ? "light" : "dark";
    root.classList.toggle("dark", !light); background?.setLight(light);
  },
  setLanguage(next) {
    language = next === "en" ? "en" : "zh-Hans";
    document.documentElement.lang = language;
    root.setAttribute("aria-label", t("选择画布项目", "Choose a canvas project"));
    sentence.setAttribute("aria-label", t("项目操作", "Project actions"));
    document.querySelector("#blank").textContent = t("从空白画布开始 →", "Start with a blank canvas →");
    if (chosen) {
      edited.textContent = chosen.kind === "project" ? dateLabel(chosen.updatedAt) : "";
      if (chosen.kind === "project" && say.firstChild?.nodeType === Node.TEXT_NODE)
        say.firstChild.nodeValue = t("接着做 ", "Continue ");
      const input = say.querySelector(".home-prompt-editor");
      if (input) labelEditor(input);
      updateAction();
    }
    if (track) {
      // The original widget prepends its action arrow before the caption.
      // Update the caption without replacing that arrow's SVG.
      track.tagL.querySelector(":scope > span:not(.ch-arw)").textContent = copy.recentProjects;
      track.tagR.firstElementChild.textContent = copy.futureProjects;
      track.clips.setAttribute("aria-label", copy.track);
      for (const cell of track.cells) {
        if (cell.item.kind === "project") cell.el.setAttribute("aria-label", cell.item.name);
        else {
          cell.el.setAttribute("aria-label", copy.now);
          if (cell.lab?.firstElementChild) cell.lab.firstElementChild.textContent = copy.now;
        }
      }
      track.live.textContent = copy.live(track.current);
      track.refreshMonitor();
    }
  },
  status(message) { document.querySelector("#status").textContent = message; },
  inspect() {
    const frame = element => { const r = element.getBoundingClientRect(); return { x: r.x, y: r.y, width: r.width, height: r.height }; };
    return { current: chosen?.id, metrics: track?.metrics, scroll: track?.scroll, target: track?.target,
      cells: track?.cells.map(cell => ({ id: cell.item.id, frame: frame(cell.el), transform: cell.el.style.transform, opacity: cell.el.style.opacity })),
      monitor: track ? frame(track.mon) : null, sidebar: null,
      light: document.documentElement.classList.contains("light"), language, visibility: document.visibilityState, errors: window.homeErrors,
      images: [...document.images].map(image => ({ loaded: image.complete && image.naturalWidth > 0, src: image.getAttribute("src") })),
      videos: [...root.querySelectorAll("video")].map(video => ({
        node: video.closest("[data-node-id]")?.dataset.nodeId, src: video.getAttribute("src"),
        paused: video.paused, muted: video.muted, loop: video.loop, inline: video.playsInline,
        time: video.currentTime, duration: Number.isFinite(video.duration) ? video.duration : null,
        ready: video.readyState, width: video.videoWidth, height: video.videoHeight,
        error: video.error?.code || null, retired: video.closest(".ch-layer")?.classList.contains("out")
      })),
      sheets: [...root.querySelectorAll(".ch-folder")].map(folder => folder.querySelectorAll(".ch-fd-sheet").length),
      layers: root.querySelectorAll(".ch-layer").length,
      gpu: !!background?.live, drawn: background?.drawn || 0 };
  },
  moveTo(id) { track?.moveTo(id, { glide: true }); },
  dispose() { track?.dispose(); track = null; background?.dispose(); background = null; }
};
document.querySelector("#blank").onclick = () => post("create", { name: state.defaultName });
document.querySelector("#continue").onclick = activate;
try { background = new H(canvas, reduced, 0, { solo: true }); }
catch (error) { window.homeErrors.push(String(error)); canvas.style.backgroundImage = 'url("poster-canvas.png")'; }
window.addEventListener("pagehide", () => window.projectHome.dispose());
post("ready");
