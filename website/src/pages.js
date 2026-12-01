const glyphs = {
  arrow: '<path d="M5 15 15 5M7 5h8v8"/>',
  right: '<path d="M3.5 10h12m-5-5 5 5-5 5"/>',
  download: '<path d="M10 2.5v10m-4-4 4 4 4-4M4 13v3.5h12V13"/>',
  home: '<path d="m3 8 7-5 7 5-2.6 8H5.6Z"/>',
  explore: '<path d="M10 2.5 17.5 10 10 17.5 2.5 10Zm0 0v15M2.5 10h15"/>',
  canvas: '<circle cx="10" cy="10" r="7.2"/><path d="M3.1 7.5h13.8M3.1 12.5h13.8"/>',
  user: '<circle cx="10" cy="7" r="2.5"/><path d="M4.2 16c.8-3 2.9-4.5 5.8-4.5s5 1.5 5.8 4.5"/>',
  pause: '<path d="M7.5 4.5v11m5-11v11"/>',
  play: '<path d="m7 4.5 8 5.5-8 5.5Z"/>',
  replay: '<path d="M3.5 9.2a6.6 6.6 0 1 1 1.7 4.7M3.5 4v5.2h5.2"/>',
  close: '<path d="m5 5 10 10M15 5 5 15"/>',
  add: '<path d="M5 10h10M10 5v10"/>',
  tune: '<path d="M3 5h14M3 10h14M3 15h14"/><circle cx="7" cy="5" r="1.5" fill="currentColor"/><circle cx="13" cy="10" r="1.5" fill="currentColor"/><circle cx="7" cy="15" r="1.5" fill="currentColor"/>'
};
export const icon = name => `<svg aria-hidden="true" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round">${glyphs[name]}</svg>`;
const mark = '<span class="mark" aria-hidden="true"><i></i><i></i><i></i></span>';
const google = `<svg class="google-mark" aria-hidden="true" viewBox="0 0 48 48"><path fill="#4285F4" d="M43.61 20.46H42V20H24v8h11.3A12 12 0 1 1 32 15.08l5.66-5.66A20 20 0 1 0 44 24c0-1.21-.11-2.39-.39-3.54Z"/><path fill="#34A853" d="M24 44a20 20 0 0 0 13.31-5.1l-6.19-5.24A12 12 0 0 1 12.7 28l-6.55 5.04A20 20 0 0 0 24 44Z"/><path fill="#FBBC05" d="M12.7 28a12 12 0 0 1 0-8L6.15 14.96a20 20 0 0 0 0 18.08L12.7 28Z"/><path fill="#EA4335" d="M24 12c3.06 0 5.84 1.15 7.96 3.04l5.66-5.66A20 20 0 0 0 6.15 14.96L12.7 20A12 12 0 0 1 24 12Z"/></svg>`;
export const releases = 'https://github.com/mmunullahmunni82-tech/ClipFlow/releases';
const skip = '<a href="#content" class="skip">跳到主要内容</a>';
const wordmark = (href = '/') => `<a href="${href}" class="wordmark" aria-label="ClipFlow 首页">${mark}<span>ClipFlow</span></a>`;
const privacyLink = '<a href="/privacy">隐私政策</a>';
const tile = (slot, index, cls = '') => `<div class="film ${cls}" data-slot="${slot}" data-tone="${index % 8}" aria-hidden="true">
  <div class="film-surface"><div class="film-etch"></div><span class="film-index">${String(index + 1).padStart(2, '0')}</span><span class="film-corner"></span></div></div>`;

export function entrancePage() {
  const rings = Array.from({ length: 3 }, (_, ring) =>
    `<div class="orbit orbit-${ring + 1}"><div class="intro-camera"><div class="orbit-track">
      ${Array.from({ length: 6 }, (_, card) => tile(`intro-${ring * 6 + card + 1}`, ring * 6 + card, 'orbit-card')).join('')}
    </div></div></div>`).join('');
  return `${skip}<main id="content" class="entrance" data-view="entrance">
    <div class="intro-stage" aria-hidden="true"><div class="intro-atmosphere"></div>
      <div class="intro-rings">${rings}</div>
      <div class="intro-shade"></div>
    </div>
    <header class="entrance-top">${wordmark()}<button type="button" class="entrance-skip" id="skip-intro">跳过开场 ${icon('right')}</button></header>
    <div class="entrance-hero">
      <p class="entrance-eyebrow"><i></i> CLIPFLOW FOR MAC</p>
      <h1>让灵感成片<span>。</span></h1>
      <div class="entrance-actions">
        <a class="button button-silver" href="${releases}">${icon('download')} 下载 App</a>
        <a class="button button-glass" href="/login">登录 ${icon('arrow')}</a>
      </div>
    </div>
    <footer class="entrance-bottom">
      <span class="os-label">Apple 芯片 · macOS 13+</span>
      <div class="entrance-controls">
        <button type="button" id="intro-play" class="round-control" aria-label="暂停开场" title="暂停开场">${icon('pause')}</button>
        <button type="button" id="intro-replay" class="round-control" aria-label="重播开场" title="重播开场">${icon('replay')}</button>
      </div>
      ${privacyLink}
    </footer>
  </main>`;
}

const rail = [
  ['home', '主页', '#create'],
  ['explore', '探索', '#explore'],
  ['canvas', '画布', 'com.clipslots.app.account://oauth/open'],
  ['user', '账号', '#account-menu']
];
export function studioPage() {
  return `${skip}<main id="content" class="studio" data-view="studio">
    <div class="wall" aria-hidden="true"><div class="wall-rows">${Array.from({ length: 5 }, (_, row) =>
      `<div class="wall-row">${Array.from({ length: 6 }, (_, col) =>
        tile(`wall-${row * 6 + col + 1}`, row * 6 + col, `film-column-${col + 1}`)).join('')}</div>`
    ).join('')}</div><div class="wall-shade"></div></div>
    <header class="studio-head">
      ${wordmark('/studio')}
      <nav class="studio-tabs" aria-label="创作导航"><a href="#create" data-mode="create">创作</a><a href="#explore" data-mode="explore">探索</a></nav>
      <a class="studio-download" href="${releases}">${icon('download')} <span>下载 App</span></a>
    </header>
    <nav class="studio-rail" aria-label="工作台导航">
      ${rail.map(([glyph, label, href]) => glyph === 'user'
        ? `<button type="button" id="studio-account" aria-expanded="false" aria-controls="account-menu"><span>${icon(glyph)}</span>${label}</button>`
        : `<a href="${href}"${glyph === 'home' || glyph === 'explore' ? ` data-mode="${href.slice(1)}"` : ' data-open-desktop'}><span>${icon(glyph)}</span>${label}</a>`).join('')}
    </nav>
    <section class="studio-account" id="account-menu" aria-label="你的账号" hidden>
      <p class="studio-email" id="studio-email"></p>
      <button type="button" id="sign-out">退出网页登录 ${icon('right')}</button>
    </section>
    <section class="studio-create" id="studio-create" aria-labelledby="studio-title">
      <h1 id="studio-title">下一个好点子<br>从这里开始</h1>
      <form class="composer" id="studio-compose" action="/studio" method="post">
        <label for="studio-draft" class="sr-only">创作提示词</label>
        <input type="text" id="studio-draft" name="draft" maxlength="1000" autocomplete="off" placeholder="写下一个画面、一段故事，或一个镜头…">
        <button type="submit" class="composer-go" id="studio-create-button"><span>打开 ClipFlow</span>${icon('arrow')}</button>
      </form>
      <div class="composer-tabs" aria-label="提示词起点"><span class="composer-options">${icon('tune')}</span>
        <button type="button" data-starter="画面：">画面</button><button type="button" data-starter="镜头：">镜头</button><button type="button" data-starter="风格：">风格</button>
      </div>
    </section>
    <section class="studio-explore" id="studio-explore" aria-labelledby="explore-title" hidden>
      <h1 id="explore-title">探索创意</h1><div id="explore-grid"></div>
    </section>
    <div id="desktop-return" class="studio-return" hidden><span>登录已验证</span><a class="button button-silver" id="retry-desktop" href="/studio">打开 ClipFlow ${icon('arrow')}</a></div>
    <p id="studio-status" class="studio-status" role="status"></p>
    <footer class="studio-footer">${privacyLink}<span>© ClipFlow</span><button class="wall-motion" id="wall-motion" type="button" hidden>暂停背景</button></footer>
  </main>`;
}

export function accountPage(initial, configured) {
  return `${skip}<main id="content" class="account-stage" data-view="account">
    <div class="account-layout">
      <section class="account-main" aria-labelledby="account-title">
        <header class="account-brand">${wordmark()}</header>
        <div class="account-card">
          <h1 id="account-title" tabindex="-1">${initial}</h1>
          <p id="account-description" class="account-description"></p>
          <div id="account-actions"></div>
          <p id="status" class="feedback" role="status"></p>
          ${configured ? '' : '<p class="preview-note">账号服务尚未开通。</p>'}
        </div>
        <footer class="account-footer"><a href="/">官网首页</a>${privacyLink}</footer>
      </section>
      <aside class="account-side" aria-label="创意影像">
        <div class="account-print" aria-hidden="true"><div class="print-plate"></div><div class="print-sphere"></div><div class="print-ridge"></div></div>
        <div class="account-media"></div>
        <button type="button" id="account-motion" class="round-control" aria-label="暂停影像" title="暂停影像" hidden>${icon('pause')}</button>
      </aside>
    </div>
  </main>`;
}

export const signIn = `<button class="button button-google" type="button" id="google">${google} 使用 Google 登录</button>
  <div class="divider" aria-hidden="true"><span>或</span></div>
  <form id="email-form" method="post" action="/login">
    <label class="sr-only" for="email">邮箱地址</label>
    <input id="email" name="email" type="email" autocomplete="email" autocorrect="off" autocapitalize="none" spellcheck="false"
           placeholder="输入邮箱地址" maxlength="254" enterkeyhint="go" aria-describedby="status" required>
    <button class="button button-ink" type="submit">发送验证码</button>
  </form>
  <p class="account-hint">首次验证将自动创建账号</p>`;

export const verifyCode = `<form id="code-form" action="/login" method="post">
    <label class="sr-only" for="code">六位验证码</label>
    <input id="code" class="code" name="code" type="text" inputmode="numeric" autocomplete="one-time-code" autocorrect="off"
           autocapitalize="none" spellcheck="false" pattern="[0-9]{6}" maxlength="6" placeholder="输入六位验证码" aria-describedby="status" enterkeyhint="done" required>
    <button class="button button-ink" type="submit">验证并继续</button>
  </form>
  <div class="aux-actions"><button id="change-email" type="button">更换邮箱</button><button id="resend" type="button">重新发送</button></div>`;

export const continueLink = (label, id = 'continue') => `<a id="${id}" class="button button-ink" href="/login">${label} ${icon('arrow')}</a>`;
export const consentActions = `<button class="button button-ink" id="approve" type="button">允许并打开 ClipFlow ${icon('arrow')}</button>
  <button class="text-action" id="deny" type="button">取消</button>`;

export function privacyPage() {
  return `${skip}<header class="privacy-header">${wordmark()}</header><main id="content" class="privacy">
    <h1>隐私政策</h1>
    <h2>账号和登录</h2>
    <p>注册或登录时，ClipFlow 通过 Supabase 验证你的邮箱，并使用邮箱和账号标识管理登录状态。使用 Google 登录时，Google 处理授权；ClipFlow 不读取 Gmail、Google Drive 或通讯录。网站和 App 分别保存登录状态；你可以在两端分别退出。</p>
    <h2>本地工作区</h2>
    <p>登录不会把 Slots、画布或 Cinemap 项目上传到本网站。如果你主动从 App 调用第三方生成服务，发送给该服务的内容由该服务按其条款处理。</p>
    <h2>联系</h2>
    <p id="privacy-contact">可通过 ClipFlow 的发行渠道联系维护者，提出账号或隐私请求。</p>
  </main>`;
}
