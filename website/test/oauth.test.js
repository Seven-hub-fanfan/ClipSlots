import { test } from 'node:test';
import assert from 'node:assert/strict';
import { authID, beginDesktop, isOwnDesktop, readDesktopReturn, safeReturn, validateConfig } from '../src/oauth.js';

const origin = 'https://clipflow.example';
const env = {
  VITE_SUPABASE_URL: 'https://clipflow-auth.supabase.co',
  VITE_SUPABASE_PUBLISHABLE_KEY: 'sb_publishable_fixture',
  VITE_CLIPFLOW_DESKTOP_CLIENT_ID: 'ee17b577-5d37-44c4-af41-727aaeac88f8'
};
const config = validateConfig(env);
const state = 'a'.repeat(43);
const challenge = 'b'.repeat(43);

test('the public bundle accepts only the expected project and credential types', () => {
  assert.ok(config);
  for (const invalid of [
    { VITE_SUPABASE_URL: 'http://clipflow-auth.supabase.co' },
    { VITE_SUPABASE_URL: 'https://clipflow-auth.supabase.co/path' },
    { VITE_SUPABASE_PUBLISHABLE_KEY: 'sb_secret_fixture' },
    { VITE_CLIPFLOW_DESKTOP_CLIENT_ID: 'client-secret' }
  ]) assert.equal(validateConfig({ ...env, ...invalid }), null);
});

test('desktop requests keep state and challenge and cannot override the trusted client or redirect', () => {
  const request = new URL(beginDesktop(config, new URLSearchParams({ state, challenge }), origin));
  assert.equal(request.origin, config.origin);
  assert.equal(request.pathname, '/auth/v1/oauth/authorize');
  assert.equal(request.searchParams.get('redirect_uri'), `${origin}/oauth/return`);
  assert.equal(request.searchParams.get('state'), state);
  assert.equal(request.searchParams.get('code_challenge'), challenge);
  assert.equal(request.searchParams.get('code_challenge_method'), 'S256');
  assert.equal(request.searchParams.get('client_id'), config.client);
  assert.equal(beginDesktop(config, new URLSearchParams({ state, challenge, redirect_uri: 'https://else.example' }), origin), null);
  assert.equal(beginDesktop(config, new URLSearchParams(`state=${state}&state=${state}&challenge=${challenge}`), origin), null);
});

test('authorization details must match the registered desktop and narrow identity scopes', () => {
  const id = 'ABCdef0123456789ABCdef0123456789';
  const details = { authorization_id: id, client: { id: config.client }, redirect_uri: `${origin}/oauth/return`, scope: 'email openid' };
  assert.equal(authID(new URLSearchParams({ authorization_id: id })), id);
  assert.equal(authID(new URLSearchParams(`authorization_id=${id}&authorization_id=${id}`)), null);
  assert.ok(isOwnDesktop(details, config, origin));
  assert.ok(!isOwnDesktop({ ...details, scope: 'email profile openid' }, config, origin));
  assert.ok(!isOwnDesktop({ ...details, client: { id: 'unexpected' } }, config, origin));
});

test('the HTTPS return page forwards only one-time codes or a cancellation with state', () => {
  const url = `${origin}/oauth/return?code=demo-authorization&state=${state}`;
  assert.equal(safeReturn(url, origin), url);
  assert.deepEqual(readDesktopReturn(new URL(url).searchParams), {
    type: 'success', url: `com.clipslots.app.account://oauth/callback?code=demo-authorization&state=${state}`
  });
  assert.equal(safeReturn(url.replace(origin, 'https://else.example'), origin), null);
  assert.equal(safeReturn(url + '&access_token=unsafe', origin), null);
  assert.equal(safeReturn(url + '#refresh_token=unsafe', origin), null);
  assert.equal(safeReturn(url + '&code=duplicate', origin), null);
  const cancel = readDesktopReturn(new URLSearchParams({ state, error: 'access_denied', error_description: 'ignored' }));
  assert.equal(cancel.type, 'cancelled');
  assert.ok(!cancel.url.includes('description'));
});
