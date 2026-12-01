const proof = /^[A-Za-z0-9_-]{43}$/;
const code = /^[A-Za-z0-9_-]{1,512}$/;
const authorization = /^[A-Za-z0-9]{32}$/;
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
export const openApp = 'com.clipslots.app.account://oauth/open';
const appCallback = 'com.clipslots.app.account://oauth/callback';
export const returnPath = '/oauth/return';

export function validateConfig(env) {
  const key = env.VITE_SUPABASE_PUBLISHABLE_KEY;
  const client = env.VITE_CLIPFLOW_DESKTOP_CLIENT_ID;
  if (!/^sb_publishable_[A-Za-z0-9_-]+$/.test(key ?? '') || !uuid.test(client ?? '')) return null;
  const raw = env.VITE_SUPABASE_URL;
  if (!/^https:\/\/[a-z0-9.-]+\.[a-z0-9-]+\/?$/i.test(raw ?? '')) return null;
  try { return { origin: new URL(raw).origin, key, client: client.toLowerCase() }; }
  catch { return null; }
}

function unique(query, name) {
  const matches = query.getAll(name);
  return matches.length === 1 ? matches[0] : null;
}

export function authID(query) {
  const value = unique(query, 'authorization_id');
  return authorization.test(value ?? '') ? value : null;
}

export function beginDesktop(config, search, websiteOrigin) {
  if (!config) return null;
  const challenge = unique(search, 'challenge');
  const state = unique(search, 'state');
  if ([...search].length !== 2 || !proof.test(challenge ?? '') || !proof.test(state ?? '')) return null;
  const url = new URL('/auth/v1/oauth/authorize', config.origin);
  url.search = new URLSearchParams({
    response_type: 'code', client_id: config.client, redirect_uri: `${websiteOrigin}${returnPath}`,
    scope: 'openid email', state, code_challenge: challenge, code_challenge_method: 'S256'
  });
  return url.href;
}

export function isOwnDesktop(details, config, websiteOrigin) {
  const scopes = new Set(details?.scope?.split(/\s+/));
  return details?.client?.id === config?.client &&
    details?.redirect_uri === `${websiteOrigin}${returnPath}` &&
    scopes.has('email') && scopes.has('openid') && scopes.size === 2;
}

export function readDesktopReturn(search, hash = '') {
  const state = unique(search, 'state');
  if (hash || !proof.test(state ?? '')) return null;
  const token = unique(search, 'code');
  if ([...search].length === 2 && code.test(token ?? '')) {
    return { type: 'success', url: `${appCallback}?${new URLSearchParams({ code: token, state })}` };
  }
  if (unique(search, 'error') === 'access_denied' && !search.has('code') &&
      [...search.keys()].every(key => ['state', 'error', 'error_description'].includes(key))) {
    return { type: 'cancelled', url: `${appCallback}?${new URLSearchParams({ error: 'access_denied', state })}` };
  }
  return null;
}

export function safeReturn(value, websiteOrigin) {
  try {
    const url = new URL(value);
    if (url.origin !== websiteOrigin || url.pathname !== returnPath || url.username || url.password) return null;
    return readDesktopReturn(url.searchParams, url.hash) ? url.href : null;
  } catch { return null; }
}
