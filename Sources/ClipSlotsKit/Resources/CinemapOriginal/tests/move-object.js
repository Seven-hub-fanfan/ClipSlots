/* Regression-only input: run the original pointer drag and release handlers. */
(() => {
  if (window.top === window) return;
  window.__clipslotsMoveObject = async () => {
    window.__clipslotsMoveEvidence = {stage: "select"};
    try {
    const w = window.__workshop;
    const object = w?.objects.find(o => !o.ph && !o.lazyPh && o.g?.position
      && !/(room|building|wall|door)/.test(o.kind.id));
    if (!object) throw new Error("No eligible original object for movement");
    const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
    if (window.__interior?.inside) await window.__interior.exit();
    for (let i = 0; i < 60; i++) await frame();
    const dims = object.kind.dims(object.p);
    const span = Math.max(dims.w, dims.h, dims.d, 3);
    const center = object.g.position.clone();
    center.y += dims.h / 2;
    w.controls.target.copy(center);
    w.camera.position.copy(center).add(center.clone().set(span * 1.8, span, span * 1.8));
    w.controls.update();
    for (let i = 0; i < 30; i++) await frame();
    w.setTool("select", true);
    w.select(object);
    w.setObjectMode("edit");
    await frame();
    await frame();
    const canvas = w.renderer.domElement;
    const project = point => {
      const p = point.clone().project(w.camera);
      return [(p.x + 1) * innerWidth / 2, (1 - p.y) * innerHeight / 2];
    };
    let hit;
    const candidates = [];
    object.g.traverse(mesh => {
      if (!mesh.isMesh) return;
      const positions = mesh.geometry.attributes.position;
      const index = mesh.geometry.index;
      const count = index?.count || positions.count;
      const step = Math.max(1, Math.floor(count / 3 / 80)) * 3;
      for (let i = 0; i + 2 < count; i += step) {
        const point = object.g.position.clone().set(0, 0, 0);
        for (let j = 0; j < 3; j++) {
          point.add(object.g.position.clone().fromBufferAttribute(positions, index ? index.getX(i + j) : i + j));
        }
        point.multiplyScalar(1 / 3);
        point.applyMatrix4(mesh.matrixWorld);
        candidates.push(point);
      }
    });
    window.__clipslotsMoveEvidence = {stage: "pick", kind: object.kind.id,
      candidates: candidates.length, mode: w.objectMode,
      camera: w.camera.position.toArray(), target: w.controls.target.toArray(),
      visible: object.g.visible, indoor: document.body.classList.contains("interior-on")};
    for (const point of candidates) {
      const xy = project(point);
      if (xy[0] < 10 || xy[0] > innerWidth - 10 || xy[1] < 10 || xy[1] > innerHeight - 10) continue;
      const pick = w.pickObj({clientX: xy[0], clientY: xy[1]});
      if (pick?.o === object) { hit = {xy, point: pick.point}; break; }
    }
    if (!hit) throw new Error("No visible original object hit for movement");
    const before = JSON.parse(JSON.stringify(w.snapOf(object)));
    const history = w.history.length;
    window.__clipslotsMoveEvidence = {stage: "drag", before, mode: w.objectMode};
    const target = hit.point.clone();
    target.x += 4;
    const end = project(target);
    if (Math.hypot(end[0] - hit.xy[0], end[1] - hit.xy[1]) < 12) end[0] += 20;
    const pointer = (type, xy, buttons) => canvas.dispatchEvent(new PointerEvent(type, {
      bubbles: true, cancelable: true, pointerId: 41, pointerType: "mouse",
      isPrimary: true, button: 0, buttons, clientX: xy[0], clientY: xy[1]
    }));
    pointer("pointermove", hit.xy, 0);
    await frame();
    pointer("pointerdown", hit.xy, 1);
    for (let i = 1; i <= 14; i++) {
      pointer("pointermove", hit.xy.map((v, n) => v + (end[n] - v) * i / 14), 1);
      await frame();
    }
    const active = w.drag?.axis;
    pointer("pointerup", end, 0);
    for (let i = 0; i < 50; i++) await frame();
    w.groundFlush();
    w.flushLater();
    w.saver.touch();
    const after = JSON.parse(JSON.stringify(w.snapOf(object)));
    window.__clipslotsMoveEvidence = {before, after, activeDragAxis: active,
      committedHistory: w.history.length > history, dragReleased: !w.drag};
    return active === "move" && !w.drag && w.history.length > history
      && Math.hypot(after.pos[0] - before.pos[0], after.pos[2] - before.pos[2]) > .25;
    } catch (error) {
      window.__clipslotsMoveEvidence.error = String(error) + "\n" + (error?.stack || "");
      return false;
    }
  };
})();
