import { defineConfig, loadEnv } from 'vite';
import { validateConfig } from './src/oauth.js';

export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, process.cwd(), 'VITE_');
  const config = validateConfig(env);
  const any = env.VITE_SUPABASE_PUBLISHABLE_KEY || env.VITE_CLIPFLOW_DESKTOP_CLIENT_ID;
  if (any && !config) throw new Error('Set the Supabase HTTPS origin, publishable key and desktop OAuth client UUID together.');
  const headers = {
    'Referrer-Policy': 'no-referrer',
    'X-Content-Type-Options': 'nosniff',
    'X-Frame-Options': 'DENY',
    'Cache-Control': 'no-store'
  };
  const policy = [
    "default-src 'self'", "script-src 'self'", "style-src 'self'", "object-src 'none'",
    "base-uri 'none'", "frame-ancestors 'none'", "form-action 'none'",
    `connect-src 'self'${config ? ` ${config.origin}` : ''}`
  ].join('; ');
  return {
    server: { headers },
    preview: { headers: { ...headers, 'Content-Security-Policy': policy } },
    plugins: [{
      name: 'clipflow-static-security-headers',
      generateBundle() {
        this.emitFile({ type: 'asset', fileName: '_headers',
          source: ['/*', ...Object.entries({ ...headers, 'Content-Security-Policy': policy })
            .map(([field, value]) => `  ${field}: ${value}`), ''].join('\n') });
      }
    }]
  };
});
