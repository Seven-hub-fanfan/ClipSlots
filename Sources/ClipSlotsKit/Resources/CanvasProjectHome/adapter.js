// Native data adapter. Geometry and gestures remain in reference-core.js.
function g(tag, className = "", parent) {
  const element = document.createElement(tag);
  element.className = className;
  parent?.appendChild(element);
  return element;
}
function W(url) { return url; }
function re(url, className, parent) {
  const image = g("img", className, parent);
  image.src = url; image.draggable = false;
  return image;
}
const Ce = { line: .0344, stick: .0824 };

// Source-bound to TapNow 0.4.316 ii/lt/ut: one moving hero, static adjacent
// cards, poster first, stable DOM during resize, and retired layer cleanup.
function sr(parent, reducedMotion = false) {
  parent.classList.add("ch-outs");
  const motion = matchMedia("(prefers-reduced-motion: reduce)");
  let current, disposed = false;
  let painted;
  const release = layer => {
    if (!layer || layer.released) return;
    layer.released = true;
    clearTimeout(layer.timer);
    for (const video of layer.root.querySelectorAll("video")) {
      video.pause(); video.removeAttribute("src"); video.load();
    }
    layer.root.remove();
  };
  const visible = () => !document.hidden && parent.style.visibility !== "hidden";
  const syncPlayback = () => {
    for (const video of current?.root.querySelectorAll("video") || []) {
      if (visible() && !reducedMotion && !motion.matches && video.hasAttribute("src")) {
        if (video.paused) video.play().catch(() => {});
      } else video.pause();
    }
  };
  const relayout = () => {
    for (const layer of new Set([painted, current])) {
      if (!layer) continue;
      const layout = ko(layer.outputs, parent.clientWidth, parent.clientHeight);
      if (layer.ambient) {
        layer.ambient.hidden = !layout.ambient || !layer.poster;
        layer.ambient.classList.toggle("wide", layout.ambient && layer.outputs[0]?.aspect < 1);
      }
      for (const [id, node] of layer.nodes) {
        const frame = layout.rects.get(id);
        if (frame) Object.assign(node.style, {
          left: `${frame.x}px`, top: `${frame.y}px`, width: `${frame.w}px`, height: `${frame.h}px`
        });
        node.style.opacity = frame ? "" : "0";
        node.classList.toggle("hero", id === layout.heroId);
      }
    }
  };
  const stopHero = layer => {
    const video = layer?.video;
    if (video) {
      video.pause(); video.removeAttribute("src"); video.load(); video.remove();
      layer.video = null;
    }
  };
  const startHero = layer => {
    const output = layer.outputs[0];
    if (layer.still || layer.video || output?.type !== "video" || !output.src) return;
    const node = layer.nodes.get(output.id);
    const video = g("video", "ch-hero-video", node);
    layer.video = video;
    video.width = Math.max(1, Math.round(640 * output.aspect)); video.height = 640;
    video.muted = true; video.defaultMuted = true; video.loop = true; video.playsInline = true;
    video.disablePictureInPicture = true; video.preload = "auto";
    if (output.poster) video.poster = output.poster;
    const ready = () => {
      if (layer.video === video) video.classList.add("ready");
    };
    if (typeof video.requestVideoFrameCallback === "function") video.requestVideoFrameCallback(ready);
    // Reduced motion deliberately displays only the still beneath the player.
    if (!output.poster || !video.requestVideoFrameCallback) video.addEventListener("loadeddata", ready, { once: true });
    video.src = output.src;
    syncPlayback();
  };
  const present = layer => {
    if (disposed || current !== layer || painted === layer) return;
    clearTimeout(layer.timer);
    // The carousel already provides positional movement. Replacing a fully
    // decoded slot in one paint avoids dual-opacity dips and ghost pixels.
    layer.root.classList.remove("out");
    const old = painted;
    painted = layer;
    release(old);
    startHero(layer);
  };
  const observer = new ResizeObserver(relayout);
  observer.observe(parent);
  document.addEventListener("visibilitychange", syncPlayback);
  motion.addEventListener("change", syncPlayback);
  const visibility = new MutationObserver(syncPlayback);
  visibility.observe(parent, { attributes: true, attributeFilter: ["style"] });
  return {
    show(view) {
      if (disposed || current?.key === view.key) return;
      const base = view.still ? view.key.replace(/~still$/, "") : view.key;
      if (current?.base === base) {
        // Promotion of the already visible preview must not replace the media
        // card. The first decoded frame lands over the exact existing poster.
        current.key = view.key;
        current.still = !!view.still;
        if (current.still) stopHero(current);
        else if (current === painted) startHero(current);
        return;
      }
      if (current && current !== painted) release(current);
      if (painted?.video) painted.video.pause();
      const root = g("div", "ch-layer out", parent);
      const outputs = (view.outputs || []).slice(0, 4);
      const layer = { root, key: view.key, base, still: !!view.still, outputs, nodes: new Map(),
        poster: outputs[0]?.type === "video" ? outputs[0]?.poster : outputs[0]?.src };
      const decoded = [];
      if (!outputs.length) g("div", "ch-motif", root).innerHTML = Qt;
      else {
        layer.ambient = g("div", "ch-amb", root);
        // A video URL is never used as a CSS background.
        if (layer.poster)
          layer.ambient.style.backgroundImage = `url("${layer.poster}")`;
        for (const output of outputs) {
          const node = g("div", `ch-nd ch-oc ${output.type}`, root);
          node.dataset.nodeId = output.id;
          layer.nodes.set(output.id, node);
          if (output.type === "pending") {
            node.innerHTML = output.was === "video"
              ? '<svg class="ch-pg" viewBox="0 0 24 24"><rect x="3" y="5" width="14" height="14" rx="2"/><path d="m17 9 4-2v10l-4-2"/></svg>'
              : '<svg class="ch-pg" viewBox="0 0 24 24"><rect x="3" y="3" width="18" height="18" rx="2"/><path d="m3 17 6-6 4 4 3-3 5 5"/><circle cx="16" cy="8" r="1.5"/></svg>';
          } else if (output.type === "video" || output.type === "image" || output.src) {
            const poster = output.type === "video" ? output.poster : output.src;
            if (poster) decoded.push(re(poster, "", node).decode().catch(() => {}));
          } else {
            const text = g("div", "ch-oc-text", node);
            g("span", "", text).textContent = output.text || "";
          }
        }
      }
      current = layer;
      relayout();
      // Keep the preceding painted layer while the next preview decodes.
      if (!decoded.length) present(layer);
      else {
        Promise.all(decoded).then(() => present(layer));
        layer.timer = setTimeout(() => present(layer), 700);
      }
    },
    focus(ids) {
      const selected = new Set(ids === null ? [] : typeof ids === "string" ? [ids] : ids || []);
      const nodes = [...current?.nodes.values() || []].filter(node => node.style.opacity !== "0");
      const found = nodes.some(node => selected.has(node.dataset.nodeId));
      for (const node of nodes) {
        node.classList.toggle("focus", selected.has(node.dataset.nodeId));
        node.classList.toggle("unfocus", found && !selected.has(node.dataset.nodeId));
      }
      return found;
    },
    nodeRects() {
      return new Map([...current?.nodes || []].filter(([, node]) => node.style.opacity !== "0")
        .map(([id, node]) => [id, node.getBoundingClientRect()]));
    },
    dispose() {
      disposed = true;
      observer.disconnect(); visibility.disconnect();
      document.removeEventListener("visibilitychange", syncPlayback);
      motion.removeEventListener("change", syncPlayback);
      release(current); release(painted); current = painted = null;
      parent.replaceChildren();
    }
  };
}
