// Run in the top frame of the native CineMap test window.
const checks = [], evidence = {};
const check = (passed, name) => checks.push({passed: !!passed, name});
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
async function waitFor(test, ms = 20_000) {
  const end = performance.now() + ms;
  while (performance.now() < end) {
    const result = await test();
    if (result) return result;
    await sleep(100);
  }
  return null;
}
const app = () => window.__cloudApp;
const studio = () => document.querySelector('#studio')?.contentWindow;
const workshopWindow = () => studio()?.document.querySelector('#ws')?.contentWindow;
const world = () => workshopWindow()?.__workshop;
const town = () => studio()?.__townTutorial ?? workshopWindow()?.__townTutorial;
const diagnostics = () => app()?.entryDiagnostics?.();
const visible = element => element && element.getClientRects().length && !element.hidden;
const stored = async id => (await fetch('/api/scenes?id=' + encodeURIComponent(id)).then(r => r.json())).data;
const find = selector => [studio()?.document, workshopWindow()?.document, document]
  .flatMap(doc => [...(doc?.querySelectorAll(selector) ?? [])]).find(visible);
const project = () => app()?.current()?.id;
const count = () => world()?.objects?.filter(o => !o.ph && !o.lazyPh).length ?? 0;
const render = () => world()?.renderer?.info?.render?.frame ?? 0;
try {
  evidence.variant = app()?.tutorialVersion?.();
  check(evidence.variant === 'town', 'Loopback home chooses the original seaside-town lesson by default');
  const starter = await waitFor(() => find('#hz-cell-tutorial') ??
    find('[data-testid="starter-tutorial"], #tutorialLink'));
  check(starter, 'Original Home has a visible tutorial entry');
  if (!starter) throw Error('Tutorial entry not visible');
  let tutorialOutcome = null;
  starter.click();
  if (starter.id === 'hz-cell-tutorial') {
    const enter = await waitFor(() => {
      const button = find('[data-testid="horizon-enter"]');
      return /进入教程|Enter tutorial/i.test(button?.textContent) ? button : null;
    });
    check(enter, 'Horizon selects the tutorial and shows its enter action');
    if (!enter) throw Error('Horizon did not select the tutorial');
    enter.click();
  }
  const intro = await waitFor(() => document.querySelector('[data-testid="town-tutorial"]'), 5_000);
  evidence.intro = intro?.textContent?.trim().slice(0, 300) ?? null;
  const start = [...(intro?.querySelectorAll('button') ?? [])]
    .find(button => visible(button) && /开始|建造|Build|Start/i.test(button.textContent));
  start?.click();
  await waitFor(() => {
    if (diagnostics()?.status === 'failed') { tutorialOutcome = 'failed'; return true; }
    if (town()?.state?.() && render() > 0 && count() > 10) { tutorialOutcome = 'rendered'; return true; }
    return false;
  }, 55_000);
  evidence.entry = diagnostics() ?? null;
  evidence.town = town()?.state?.() ?? null;
  evidence.firstRender = {frame: render(), objects: count()};
  check(tutorialOutcome === 'rendered', 'Original tutorial hydrates its town and renders actual objects');
  if (tutorialOutcome !== 'rendered') throw Error('Tutorial failed to render');
  const progress = await waitFor(() => find('[data-testid="town-progress"]'));
  const steps = [...(progress?.querySelectorAll('li') ?? [])].map(row => row.textContent.trim()).filter(Boolean);
  evidence.steps = steps;
  check(steps.length === 4, 'Original tutorial displays all four progress steps');
  const toolbar = progress?.getBoundingClientRect();
  evidence.toolbar = toolbar?.toJSON();
  check(toolbar && toolbar.top >= 0 && toolbar.top < 130 && toolbar.height < 95,
    'Tutorial progress is compact and placed above the editor content');
  const resume = progress?.querySelector('[data-testid="town-resume"]');
  const guide = () => find('.town-tutorial, [data-testid="town-tutorial-card"]');
  if (resume?.getAttribute('aria-expanded') === 'false') resume.click();
  const coach = await waitFor(() => guide()?.textContent?.trim(), 8_000);
  evidence.coach = coach?.slice(0, 600) ?? null;
  check(coach, 'Tutorial checklist opens in the actual editor');

  const townID = project();
  await waitFor(() => diagnostics()?.status === 'interactive');
  const persisted = await waitFor(async () => {
    if (!townID || await app().saveNow() !== true) return null;
    const record = await stored(townID);
    return record?.data?.objects?.length > 10 && !record.data.pending && record.data.ground?.bytes > 0 ? record : null;
  });
  check(persisted, 'Tutorial saves a populated world with terrain to the local project');
  if (!persisted) throw Error('Tutorial autosave failed');
  evidence.saved = {revision: persisted.revision, objects: persisted.data.objects.length,
    groundBytes: persisted.data.ground.bytes};
  await app().leaveProject();
  check(await waitFor(() => !document.querySelector('#home')?.hidden), 'Tutorial leaves through the original project flow');
  await app().openProject(townID);
  check(await waitFor(() => diagnostics()?.status === 'interactive' &&
    diagnostics()?.initSource === 'saved-scene' && project() === townID && count() > 10, 45_000),
  'Reopening the tutorial restores the saved town and its rendered objects');
  evidence.reopened = diagnostics() ?? null;

  const health = await fetch('/api/agent/health').then(r => r.json());
  evidence.model = health.capabilities?.model;
  if (health.capabilities?.model?.model === 'fixture-flash') {
    await app().leaveProject();
    await app().newProject({id: 'blank', name: 'Blank', name_zh: '空白'}, {name: 'CineMap tool fixture'});
    const agent = await waitFor(() => {
      const value = studio()?.__agent;
      return diagnostics()?.status === 'interactive' && value?.schemas?.().some(row => row.name === 'add_object') ? value : null;
    }, 30_000);
    check(agent, 'Blank world exposes the original assistant and its add_object executor');
    if (!agent) throw Error('Original assistant did not load');
    evidence.originalTools = agent.schemas().map(row => row.name).sort();
    const id = project(), before = count();
    const prompt = '请在 x=6、z=7 放置白色立方体作为验证方块，再加一条固定全景镜头。等工具成功后回复。';
    let reply;
    Promise.resolve(agent.chat(prompt)).then(value => { reply = value; }, error => { reply = {error: error.message}; });
    const cube = await waitFor(() => world()?.snapObjects?.().find(o =>
      o.kind === 'kit:clipflow_cube' && Math.abs(o.pos?.[0] - 6) < 0.01 && Math.abs(o.pos?.[2] - 7) < 0.01), 40_000);
    check(cube && await waitFor(() => count() === before + 1),
      'Assistant places exactly one rendered cube at the requested scene coordinates');
    evidence.tool = {before, after: count(), cube: cube ?? null, reply: reply?.error ?? null};
    if (!cube) throw Error('Assistant did not place the fixture cube');
    // These are direct reads of the pinned executor, independent of the model whitelist.
    const support = async (name, args) => {
      if (!evidence.originalTools.includes(name)) return {registered: false};
      try {
        const {result} = await agent.runTool(name, args);
        return {registered: true, result};
      } catch (error) { return {registered: true, error: error.message}; }
    };
    const shot = await waitFor(async () => (await support('shoot', {op: 'list'})).result?.shots?.find(
      row => row.name === '验证固定全景'), 30_000);
    evidence.editorControls = {
      blocking: await support('block_state', {}),
      assets: await support('find_assets', {query: '灯塔', k: 4}),
      techniques: await support('shoot', {op: 'techniques'}),
      shot,
    };
    check(evidence.editorControls.assets.result && !evidence.editorControls.assets.result.error,
      'Original asset search can supply scene assets to the local assistant');
    check(shot?.id, 'Assistant creates a real fixed camera shot in the original executor');
    const saved = await waitFor(async () => {
      if (await app().saveNow() !== true) return null;
      const record = await stored(id);
      return record?.data?.objects?.some(o => o.wid === cube.wid) ? record : null;
    });
    check(saved, 'Tool-created object survives native scene save and server readback');
    check(shot && saved?.data?.layers?.shots?.shots?.some(s => s.id === shot.id),
      'Original scene save contains the actual camera shot');
    await app().leaveProject();
    await app().openProject(id);
    check(await waitFor(() => diagnostics()?.status === 'interactive' &&
      world()?.snapObjects?.().some(o => o.wid === cube.wid && o.kind === cube.kind), 40_000),
    'Tool-created object reappears after reopening the blank world');
    let restored;
    check(shot && await waitFor(async () => {
      restored = await studio()?.__agent?.runTool('shoot', {op: 'list'});
      return restored?.result?.shots?.some(s => s.id === shot.id && s.dur === shot.dur);
    }), 'Saving and reopening restores the camera shot after its editor layer loads');
    evidence.editorControls.restoredShot = restored?.result ?? null;
    await app().leaveProject();
    await app().openProject(townID);
    await waitFor(() => project() === townID && diagnostics()?.status === 'interactive' &&
      diagnostics()?.stages?.entryEnded > 0 && count() > 840);
  }
} catch (error) {
  evidence.error = {message: error.message, stack: error.stack};
  evidence.body = document.body?.innerText?.slice(-1200);
  evidence.frameBody = studio()?.document?.body?.innerText?.slice(0, 1000);
  check(false, error.message);
}
return {checks, evidence};
