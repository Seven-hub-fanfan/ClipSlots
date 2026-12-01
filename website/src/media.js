import { icon } from './pages.js';

export const motionPreference = matchMedia('(prefers-reduced-motion: reduce)');
const root = '/media/';
let manifest;

function file(path, suffix) {
  if (typeof path !== 'string' || !/^[A-Za-z0-9_./-]+$/.test(path) ||
      path.split('/').some(part => !part || part === '.' || part === '..') || !suffix.test(path)) return '';
  return root + path;
}

function videoEntry(input) {
  return {
    src: file(input?.src, /\.(mp4|webm)$/i),
    poster: file(input?.poster, /\.(webp|jpg|jpeg|png|avif)$/i),
    title: typeof input?.title === 'string' ? input.title.slice(0, 100) : ''
  };
}

function configured() {
  manifest ??= fetch(`${root}media.json`).then(res => res.ok ? res.json() : ({})).then(raw => {
    const intro = Array.from({ length: 18 }, (_, index) => videoEntry(raw?.intro?.[`intro-${index + 1}`]));
    const wall = Array.from({ length: 30 }, (_, index) => {
      const own = videoEntry(raw?.wall?.[`wall-${index + 1}`]);
      return own.src || own.poster ? own : (intro[index] ?? {});
    });
    return { intro, wall, login: {
      src: file(raw?.login?.src, /\.webp$/i),
      still: file(raw?.login?.still, /\.(webp|jpg|jpeg|png|avif)$/i)
    } };
  }).catch(() => ({ intro: [], wall: [], login: {} }));
  return manifest;
}

function setControl(button, paused, name) {
  const label = `${paused ? '播放' : '暂停'}${name}`;
  button.innerHTML = icon(paused ? 'play' : 'pause');
  button.setAttribute('aria-label', label);
  button.title = label;
}

function createFilm(tile, source) {
  if (!source?.poster && !source?.src) return null;
  const surface = tile.querySelector('.film-surface');
  const image = source.poster ? makeImage(source.poster) : null;
  if (image) {
    image.className = 'film-poster';
    surface.prepend(image);
  }
  if (!source.src) return null;
  const video = document.createElement('video');
  video.className = 'film-video';
  video.width = 480;
  video.height = 270;
  video.muted = true;
  video.defaultMuted = true;
  video.playsInline = true;
  video.loop = true;
  video.preload = 'none';
  video.disablePictureInPicture = true;
  video.addEventListener('playing', () => tile.classList.add('has-playing-frame'));
  video.addEventListener('error', () => tile.classList.remove('has-playing-frame'));
  surface.append(video);
  let started = false;
  return {
    tile, video, sync(active) {
      if (active && !started) { started = true; video.src = source.src; }
      if (active) void video.play().catch(() => {});
      else if (!video.paused) video.pause();
    }
  };
}

function makeImage(src) {
  const image = new Image();
  image.alt = '';
  image.decoding = 'async';
  image.src = src;
  return image;
}

export function mountIntro(stage) {
  let active = true;
  let revealed = false;
  let paused = false;
  let timer;
  let clips = [];
  const play = stage.querySelector('#intro-play');
  const skip = stage.querySelector('#skip-intro');
  const replay = stage.querySelector('#intro-replay');
  const release = () => {
    clearTimeout(timer);
    revealed = true;
    stage.classList.remove('is-intro');
    skip.hidden = true;
  };
  const sync = () => {
    const playing = active && !paused && !document.hidden && !motionPreference.matches;
    stage.classList.toggle('is-paused', !playing);
    setControl(play, !playing, '开场');
    for (const clip of clips) clip.sync(playing);
  };
  const start = () => {
    clearTimeout(timer);
    if (motionPreference.matches) { release(); sync(); return; }
    stage.classList.remove('is-intro');
    // Reset only the one-shot camera and reveal; the three rings keep rotating.
    void stage.offsetWidth;
    stage.classList.add('is-intro');
    skip.hidden = false;
    paused = false;
    revealed = false;
    timer = setTimeout(release, 3500);
    sync();
  };
  const preference = () => {
    replay.hidden = play.hidden = motionPreference.matches;
    if (motionPreference.matches || !revealed) release();
    sync();
  };
  skip.addEventListener('click', () => {
    release();
    stage.querySelector('.entrance-actions a').focus();
  });
  play.addEventListener('click', () => { paused = !paused; if (paused) release(); sync(); });
  replay.addEventListener('click', () => {
    for (const clip of clips) if (clip.video.readyState) clip.video.currentTime = 0;
    start();
  });
  stage.querySelector('.entrance-actions').addEventListener('focusin', release);
  document.addEventListener('visibilitychange', sync);
  motionPreference.addEventListener('change', preference);
  preference();
  start();
  void configured().then(({ intro }) => {
    if (!active || !stage.isConnected) return;
    clips = [...stage.querySelectorAll('.orbit-card')].map((tile, index) => createFilm(tile, intro[index])).filter(Boolean);
    sync();
  });
  return () => {
    active = false;
    clearTimeout(timer);
    sync();
    document.removeEventListener('visibilitychange', sync);
    motionPreference.removeEventListener('change', preference);
  };
}

export function mountAccountMedia(stage) {
  let active = true;
  let paused = false;
  let login;
  const box = stage.querySelector('.account-media');
  const button = stage.querySelector('#account-motion');
  const sync = () => {
    if (!active || (!login?.src && !login?.still)) return;
    const reduced = motionPreference.matches;
    const frozen = paused || document.hidden || reduced;
    button.hidden = reduced || !login.src;
    setControl(button, paused, '影像');
    const src = frozen || !login.src ? login.still : login.src;
    if ((box.dataset.src ?? '') === src) return;
    box.dataset.src = src;
    box.replaceChildren();
    if (!src) return;
    const image = makeImage(src);
    image.addEventListener('error', () => image.remove());
    box.append(image);
  };
  button.addEventListener('click', () => { paused = !paused; sync(); });
  document.addEventListener('visibilitychange', sync);
  motionPreference.addEventListener('change', sync);
  void configured().then(result => { if (active) { login = result.login; sync(); } });
  return () => {
    active = false;
    document.removeEventListener('visibilitychange', sync);
    motionPreference.removeEventListener('change', sync);
  };
}

export function mountStudioMedia(stage) {
  let active = true;
  let paused = false;
  let mode = 'create';
  let clips = [];
  const button = stage.querySelector('#wall-motion');
  const visible = new Set();
  const sync = () => {
    const play = active && mode === 'create' && !document.hidden && !motionPreference.matches && !paused;
    button.hidden = !clips.length || motionPreference.matches || mode !== 'create';
    button.textContent = paused ? '播放背景' : '暂停背景';
    for (const clip of clips) clip.sync(play && (!observer || visible.has(clip.tile)));
  };
  const observer = 'IntersectionObserver' in window ? new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (entry.isIntersecting) visible.add(entry.target);
      else visible.delete(entry.target);
    }
    sync();
  }, { threshold: .15 }) : null;
  button.addEventListener('click', () => { paused = !paused; sync(); });
  document.addEventListener('visibilitychange', sync);
  motionPreference.addEventListener('change', sync);
  void configured().then(({ intro, wall }) => {
    if (!active || !stage.isConnected) return;
    clips = [...stage.querySelectorAll('.wall-row .film')].map((tile, index) => createFilm(tile, wall[index])).filter(Boolean);
    clips.forEach(clip => observer?.observe(clip.tile));
    const grid = stage.querySelector('#explore-grid');
    const entries = [...new Map([...wall, ...intro].filter(item => item?.src).map(item => [item.src, item])).values()];
    for (const [index, entry] of entries.entries()) {
      const card = document.createElement('article');
      const video = document.createElement('video');
      video.width = 480;
      video.height = 270;
      video.controls = true;
      video.playsInline = true;
      video.preload = 'none';
      video.setAttribute('loading', 'lazy');
      video.src = entry.src;
      if (entry.poster) video.poster = entry.poster;
      const label = document.createElement('h2');
      label.textContent = entry.title || `样片 ${String(index + 1).padStart(2, '0')}`;
      video.setAttribute('aria-label', label.textContent);
      card.append(video, label);
      grid.append(card);
    }
    if (!entries.length) {
      const message = document.createElement('p');
      message.className = 'explore-empty';
      message.textContent = '暂未发布样片。';
      grid.append(message);
    }
    sync();
  });
  return {
    mode(next) {
      mode = next;
      if (next === 'create') stage.querySelectorAll('#explore-grid video').forEach(video => video.pause());
      sync();
    },
    dispose() {
      active = false;
      sync();
      observer?.disconnect();
      document.removeEventListener('visibilitychange', sync);
      motionPreference.removeEventListener('change', sync);
    }
  };
}
