import { test } from 'node:test';
import assert from 'node:assert/strict';
import { fetchStars } from '../../site/src/lib/stars.mjs';

const res = (status, body) => ({ ok: status >= 200 && status < 300, status, json: async () => body });

test('disabled: no request, no count', async () => {
  let called = false;
  assert.equal(await fetchStars({ enabled: false, fetchImpl: () => { called = true; } }), null);
  assert.equal(called, false);
});

test('reads stargazers_count and sends the token', async () => {
  let seen;
  const n = await fetchStars({ enabled: true, token: 't0k', fetchImpl: async (url, opts) => { seen = { url, opts }; return res(200, { stargazers_count: 7 }); } });
  assert.equal(n, 7);
  assert.equal(seen.url, 'https://api.github.com/repos/smphys-afk/quadlethub');
  assert.equal(seen.opts.headers.Authorization, 'Bearer t0k');
});

test('rate limit, network error and odd bodies hide the count', async () => {
  assert.equal(await fetchStars({ enabled: true, fetchImpl: async () => res(403, { message: 'rate limit' }) }), null);
  assert.equal(await fetchStars({ enabled: true, fetchImpl: async () => { throw new Error('offline'); } }), null);
  assert.equal(await fetchStars({ enabled: true, fetchImpl: async () => res(200, {}) }), null);
  assert.equal(await fetchStars({ enabled: true, fetchImpl: async () => res(200, { stargazers_count: '5' }) }), null);
});

test('a slow API times out instead of hanging the build', async () => {
  const hang = (url, opts) => new Promise((_, reject) => opts.signal.addEventListener('abort', () => reject(new Error('aborted'))));
  assert.equal(await fetchStars({ enabled: true, timeoutMs: 50, fetchImpl: hang }), null);
});
