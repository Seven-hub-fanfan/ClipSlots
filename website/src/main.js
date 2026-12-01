import './style.css';
import { accountPage, consentActions, continueLink, entrancePage, privacyPage, signIn, studioPage, verifyCode } from './pages.js';
import { authID, beginDesktop, isOwnDesktop, openApp, readDesktopReturn, safeReturn, validateConfig } from './oauth.js';
import { mountAccountMedia, mountIntro, mountStudioMedia } from './media.js';

const site = document.querySelector('#site');
const config = validateConfig(import.meta.env);
const origin = window.location.origin;
const route = window.location.pathname.replace(/\/$/, '') || '/';
const search = new URLSearchParams(window.location.search);
const initialHash = window.location.hash;
const internal = '/oauth/consent';
const googleContext = 'clipflow.google.pending';
const storageKey = 'clipflow.web.account';
const $ = (selector) => document.querySelector(selector);
let disposeView = () => {};
function render(markup, mount) {
  disposeView();
  site.innerHTML = markup;
  disposeView = mount?.(site.firstElementChild?.nextElementSibling ?? site.firstElementChild) ?? (() => {});
}
function showAccount(title, enabled) {
  render(accountPage(title, enabled), mountAccountMedia);
}
const actions = (markup) => { $('#account-actions').innerHTML = markup; };
const setStatus = (message = '', bad = false) => {
  const element = $('#status');
  element.textContent = message;
  element.classList.toggle('error', bad);
};
const setTitle = (title, description = '', focus = false) => {
  const heading = $('#account-title');
  heading.textContent = title;
  $('#account-description').textContent = description;
  document.title = `${title} · ClipFlow`;
  if (focus) heading.focus({ preventScroll: true });
};
const queryFor = id => id ? `?${new URLSearchParams({ authorization_id: id })}` : '';

function support() {
  const email = import.meta.env.VITE_CLIPFLOW_SUPPORT_EMAIL ?? '';
  if (!/^[^\s@?&<>:]+@[A-Za-z0-9.-]+\.[A-Za-z]+$/.test(email)) return;
  const link = document.createElement('a');
  link.href = `mailto:${email}`;
  link.textContent = email;
  $('#privacy-contact').replaceChildren('如需访问、删除或更正账号信息，请联系 ', link, '。');
}

let authClient;
async function client() {
  if (!config) return null;
  authClient ??= import('@supabase/supabase-js').then(({ createClient }) =>
    createClient(config.origin, config.key, {
      auth: { flowType: 'pkce', detectSessionInUrl: false, storageKey }
    }).auth);
  return authClient;
}

async function appLink(result, initiate) {
  if (!result) { showInvalid(); return; }
  const good = result.type === 'success';
  // The desktop can still use the verified code if the browser cannot restore its session.
  if (good && config) {
    try {
      const auth = await client();
      const user = await confirmedUser(auth);
      if (user) {
        showStudio(auth, user, result.url);
        if (initiate) window.location.assign(result.url);
        return;
      }
    } catch { /* Fall back to the manual desktop return. */ }
  }
  setTitle(good ? '登录已验证' : '已取消授权', good ? '浏览器会请求打开 ClipFlow。也可以点下面的按钮。' : '你可以返回 App，稍后再登录。');
  actions(continueLink(good ? '打开 ClipFlow' : '返回 ClipFlow'));
  $('#continue').href = result.url;
  if (initiate) window.location.assign(result.url);
}

function showInvalid(message = '请回到 ClipFlow，重新打开登录网页。') {
  setTitle('登录请求已失效', message);
  actions(continueLink('返回网页登录'));
}

async function confirmedUser(auth) {
  const { data, error } = await auth.getUser();
  if (error && ![401, 403].includes(error.status) && error.name !== 'AuthSessionMissingError') throw error;
  return data?.user?.email && data.user.email_confirmed_at ? data.user : null;
}

function showStudio(auth, user, desktopReturn) {
  document.title = '创作工作台 · ClipFlow';
  render(studioPage(), stage => {
    const media = mountStudioMedia(stage);
    const menu = $('#account-menu');
    const account = $('#studio-account');
    const draft = $('#studio-draft');
    const submit = $('#studio-create-button');
    const status = $('#studio-status');
    $('#studio-email').textContent = user.email;
    stage.querySelector('[data-open-desktop]').href = openApp;
    if (desktopReturn) {
      $('#desktop-return').hidden = false;
      $('#retry-desktop').href = desktopReturn;
    }
    const selectMode = () => {
      const mode = window.location.hash === '#explore' ? 'explore' : 'create';
      for (const control of stage.querySelectorAll('[data-mode]')) {
        if (control.dataset.mode === mode) control.setAttribute('aria-current', 'page');
        else control.removeAttribute('aria-current');
      }
      $('#studio-create').hidden = mode !== 'create';
      $('#studio-explore').hidden = mode !== 'explore';
      stage.classList.toggle('is-exploring', mode === 'explore');
      media.mode(mode);
    };
    selectMode();
    window.addEventListener('hashchange', selectMode);
    const setMenu = (open, refocus = false) => {
      menu.hidden = !open;
      account.setAttribute('aria-expanded', String(open));
      if (refocus) account.focus();
    };
    account.addEventListener('click', () => setMenu(menu.hidden));
    stage.addEventListener('click', event => {
      if (!menu.hidden && !menu.contains(event.target) && !account.contains(event.target)) setMenu(false);
    });
    stage.addEventListener('keydown', event => {
      if (event.key === 'Escape' && !menu.hidden) setMenu(false, true);
    });
    $('#sign-out').addEventListener('click', async event => {
      const button = event.currentTarget;
      button.disabled = true;
      try {
        const { error } = await auth.signOut({ scope: 'local' });
        if (error) throw error;
        window.location.replace('/');
      } catch {
        button.disabled = false;
        status.textContent = '退出未完成，请重试。';
      }
    });
    const update = () => { submit.querySelector('span').textContent = draft.value.trim() ? '复制并打开' : '打开 ClipFlow'; };
    draft.addEventListener('input', () => { update(); status.textContent = ''; });
    for (const button of stage.querySelectorAll('[data-starter]')) {
      button.addEventListener('click', () => {
        const start = draft.value.trimEnd();
        const text = `${start}${start ? '　' : ''}${button.dataset.starter}`;
        if (text.length <= draft.maxLength) draft.value = text;
        draft.focus();
        draft.setSelectionRange(draft.value.length, draft.value.length);
        update();
      });
    }
    $('#studio-compose').addEventListener('submit', async event => {
      event.preventDefault();
      if (submit.disabled) return;
      const text = draft.value.trim();
      if (!text) { window.location.assign(openApp); return; }
      submit.disabled = true;
      try {
        await navigator.clipboard.writeText(text);
        status.textContent = '已复制提示词。';
        window.location.assign(openApp);
      } catch {
        draft.focus();
        draft.select();
        status.textContent = '请手动复制提示词，再用左侧「画布」打开 App。';
      } finally { submit.disabled = false; }
    });
    return () => {
      media.dispose();
      window.removeEventListener('hashchange', selectMode);
    };
  });
}

async function displayStudio() {
  showAccount('正在进入工作台', Boolean(config));
  if (!config) {
    actions(continueLink('返回官网'));
    $('#continue').href = '/';
    return;
  }
  try {
    const auth = await client();
    const user = await confirmedUser(auth);
    if (!user) { window.location.replace('/login'); return; }
    showStudio(auth, user);
  } catch {
    setTitle('暂时无法连接');
    setStatus('请检查网络连接后重试。', true);
    actions(continueLink('重试'));
    $('#continue').href = '/studio';
  }
}

async function displayAccount() {
  showAccount('欢迎回来', Boolean(config));
  if (!config) {
    actions(signIn);
    document.querySelectorAll('#account-actions button, #account-actions input').forEach(element => { element.disabled = true; });
    return;
  }
  try {
    const auth = await client();
    if (route === '/auth/callback') {
      const context = authID(new URLSearchParams({ authorization_id: sessionStorage.getItem(googleContext) ?? '' }));
      sessionStorage.removeItem(googleContext);
      const code = search.getAll('code');
      if (code.length !== 1 || !/^[A-Za-z0-9_-]{1,512}$/.test(code[0]) || search.has('error') || initialHash) {
        showInvalid('Google 登录未完成，请重试。'); return;
      }
      setTitle('正在确认登录');
      const { error } = await auth.exchangeCodeForSession(code[0]);
      if (error) { showInvalid('Google 登录未完成，请重试。'); return; }
      window.location.replace(context ? internal + queryFor(context) : '/studio');
      return;
    }
    const id = authID(search);
    if (route === internal && !id) { showInvalid(); return; }
    const user = await confirmedUser(auth);
    if (!user) {
      await displaySignIn(auth, id); return;
    }
    if (id) { await displayConsent(auth, id, user.email); return; }
    window.location.replace('/studio');
  } catch {
    setTitle('暂时无法连接');
    setStatus('请检查网络连接后重试。', true);
    actions(continueLink('重试'));
    $('#continue').href = route === internal && authID(search) ? internal + queryFor(authID(search)) : '/login';
  }
}

async function displayConsent(auth, id, email) {
  setTitle('正在连接 ClipFlow');
  const { data, error } = await auth.oauth.getAuthorizationDetails(id);
  if (error || !data) { showInvalid(); return; }
  if (!('authorization_id' in data)) {
    const next = safeReturn(data.redirect_url, origin);
    if (!next) { showInvalid(); return; }
    window.location.replace(next);
    return;
  }
  if (data.authorization_id !== id || !isOwnDesktop(data, config, origin)) { showInvalid(); return; }
  setTitle('打开 ClipFlow', `将使用 ${email} 登录桌面 App。`);
  actions(consentActions);
  const decision = (approve) => async () => {
    $('#approve').disabled = true;
    $('#deny').disabled = true;
    setStatus();
    try {
      const { data, error } = await (approve ? auth.oauth.approveAuthorization(id) : auth.oauth.denyAuthorization(id));
      const next = !error && safeReturn(data?.redirect_url, origin);
      if (!next) throw new Error('Invalid authorization result');
      window.location.replace(next);
    } catch {
      $('#approve').disabled = false;
      $('#deny').disabled = false;
      setStatus('没有完成授权。请重试，或从 App 重新打开登录网页。', true);
    }
  };
  $('#approve').addEventListener('click', decision(true));
  $('#deny').addEventListener('click', decision(false));
}

function authMessage(error, phase) {
  if (error?.status === 429 || ['over_email_send_rate_limit', 'over_request_rate_limit'].includes(error?.code)) {
    return '操作太频繁，请稍后再试。';
  }
  if (error?.code === 'email_address_not_authorized') return '此邮箱目前未加入测试，请使用获准的邮箱。';
  if (phase === 'verify' && ['otp_expired', 'validation_failed'].includes(error?.code)) return '验证码无效或已过期，请重试。';
  return phase === 'google' ? '暂时无法使用 Google 登录，请稍后再试。' : '没有完成验证，请检查网络后重试。';
}

function busyForm(form, work) {
  form.addEventListener('submit', async event => {
    event.preventDefault();
    const button = form.querySelector('[type="submit"]');
    if (button.disabled) return;
    const initial = button.innerHTML;
    button.textContent = '正在处理…';
    button.disabled = true;
    const idle = () => { button.disabled = false; button.innerHTML = initial; };
    try { await work(); } finally { if (form.isConnected) idle(); }
  });
}

async function displaySignIn(auth, id, initialEmail = '', focus = false) {
  setTitle('欢迎回来', id ? '登录后继续打开 ClipFlow。' : '登录 ClipFlow 或创建账号。', focus);
  actions(signIn);
  $('#email').value = initialEmail;
  $('#google').addEventListener('click', async () => {
    const button = $('#google');
    button.disabled = true;
    setStatus('正在打开 Google…');
    try {
      sessionStorage.setItem(googleContext, id ?? '');
      const redirectTo = `${origin}/auth/callback`;
      const { error } = await auth.signInWithOAuth({ provider: 'google', options: { redirectTo } });
      if (error) throw error;
    } catch (error) {
      sessionStorage.removeItem(googleContext);
      button.disabled = false;
      setStatus(authMessage(error, 'google'), true);
    }
  });
  busyForm($('#email-form'), async () => {
    const email = $('#email').value.trim();
    setStatus();
    try {
      const { error } = await auth.signInWithOtp({ email, options: { shouldCreateUser: true } });
      if (error) throw error;
      showVerify(auth, id, email);
    } catch (error) { setStatus(authMessage(error, 'send'), true); }
  });
}

function showVerify(auth, id, email) {
  setTitle('输入验证码', email, true);
  actions(verifyCode);
  const input = $('#code');
  input.addEventListener('input', () => { input.removeAttribute('aria-invalid'); setStatus(); });
  const resend = $('#resend');
  const startTimer = () => {
    const cutoff = Date.now() + 60_000;
    const update = () => {
      const remaining = Math.max(0, Math.ceil((cutoff - Date.now()) / 1000));
      resend.disabled = remaining > 0;
      resend.textContent = remaining ? `${remaining} 秒后重发` : '重新发送';
      if (remaining && resend.isConnected) setTimeout(update, 1000);
    };
    update();
  };
  startTimer();
  $('#change-email').addEventListener('click', () => { setStatus(); displaySignIn(auth, id, email, true); });
  resend.addEventListener('click', async () => {
    resend.disabled = true;
    try {
      const { error } = await auth.signInWithOtp({ email, options: { shouldCreateUser: true } });
      if (error) throw error;
      setStatus('已发送新的验证码。');
      startTimer();
    } catch (error) { setStatus(authMessage(error, 'send'), true); resend.disabled = false; }
  });
  busyForm($('#code-form'), async () => {
    setStatus();
    try {
      const { data, error } = await auth.verifyOtp({ email, token: input.value, type: 'email' });
      if (error) throw error;
      if (!data?.user?.email_confirmed_at) throw new Error('Email is unverified');
      window.location.replace(id ? internal + queryFor(id) : '/studio');
    } catch (error) {
      input.setAttribute('aria-invalid', 'true');
      input.focus();
      setStatus(authMessage(error, 'verify'), true);
    }
  });
}

if (route === '/') {
  render(entrancePage(), mountIntro);
  if (config) {
    try {
      if (localStorage.getItem(storageKey)) void client().then(confirmedUser).then(user => {
        if (user) window.location.replace('/studio');
      }).catch(() => {});
    } catch { /* Private browsing still has an accessible sign-in entry. */ }
  }
}
else if (route === '/studio') void displayStudio();
else if (route === '/privacy') { site.innerHTML = privacyPage(); document.title = '隐私政策 · ClipFlow'; support(); }
else if (route === '/oauth/start') {
  showAccount('正在连接 ClipFlow', Boolean(config));
  const target = beginDesktop(config, search, origin);
  if (target && !initialHash) window.location.replace(target);
  else showInvalid(config ? undefined : '账号服务尚未开通。');
} else if (route === '/oauth/return') {
  window.history.replaceState(null, '', route);
  showAccount('打开 ClipFlow', true);
  void appLink(config ? readDesktopReturn(search, initialHash) : null, Boolean(config));
} else if (['/login', internal, '/auth/callback'].includes(route)) {
  if (route === '/auth/callback') window.history.replaceState(null, '', route);
  void displayAccount();
} else {
  showAccount('找不到此页面', true);
  actions(continueLink('返回官网'));
  $('#continue').href = '/';
}
