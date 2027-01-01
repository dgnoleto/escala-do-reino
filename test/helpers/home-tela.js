// Tela inicial da igreja com sessão e servidor simulados (#87)
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';

const cacheDir = path.resolve('node_modules/.cache');
fs.mkdirSync(cacheDir, { recursive: true });
const bundlePath = path.join(cacheDir, `home-tela-${process.pid}.bundle.mjs`);
await build({
  entryPoints: ['./src/components/ChurchHomePage.jsx'],
  outfile: bundlePath,
  bundle: true,
  format: 'esm',
  platform: 'node',
  external: ['react', 'react-dom', 'lucide-react'],
  jsx: 'automatic',
  plugins: [{
    name: 'sessao-e-servidor-simulados',
    setup(builder) {
      builder.onResolve({ filter: /(AuthContext|supabaseClient)$/ }, ({ path: p }) => ({ path: p, namespace: 'home' }));
      builder.onLoad({ filter: /.*/, namespace: 'home' }, ({ path: p }) => ({
        contents: p.endsWith('AuthContext')
          ? 'export const useAuth = () => globalThis.__home.auth;'
          : `const rpc = (...a) => globalThis.__home.rpc(...a);
             export const supabase = { rpc, schema: () => ({ rpc }), storage: { from: () => ({}) } };`,
        loader: 'js',
      }));
    },
  }],
});
const { default: ChurchHomePage } = await import(pathToFileURL(bundlePath).href);
fs.rmSync(bundlePath);

export async function mountHome({ admin = false, planning }) {
  const previousWindow = globalThis.window;
  const churchId = '08700000-0000-4000-8000-000000000001';
  const planningCalls = [];
  globalThis.window = {
    sessionStorage: { getItem: () => null, setItem() {}, removeItem() {} },
    addEventListener() {}, removeEventListener() {},
  };
  globalThis.__home = {
    auth: {
      session: { user: { id: 'user-test' } },
      sessionId: 1,
      churchAccess: { church_id: churchId, church_name: 'Igreja Teste', is_admin: admin, display_name: 'Pessoa' },
      availableAccesses: [],
    },
    rpc: async (fn, params) => {
      if (fn !== 'can_open_event_planning') return { data: [], error: null };
      planningCalls.push(params);
      return planning();
    },
  };
  let renderer;
  await act(async () => { renderer = TestRenderer.create(React.createElement(ChurchHomePage)); });
  const find = (id) => renderer.root.findAll(n => typeof n.type === 'string' && n.props.id === id);
  return {
    churchId,
    planningCalls,
    has: (id) => find(id).length > 0,
    text: () => JSON.stringify(renderer.toJSON()),
    click: (id) => act(async () => { find(id)[0].props.onClick(); }),
    goHome: () => act(async () => { renderer.root.find(n => typeof n.type === 'function' && n.props.onBack).props.onBack(); }),
    unmount: async () => {
      await act(async () => renderer.unmount());
      globalThis.window = previousWindow;
    },
  };
}
