// node --test scripts/server_functions.test.mjs
// Runs the server functions against stand-ins for Supabase, Google and Firebase.
import assert from 'node:assert/strict';
import { createVerify, generateKeyPairSync } from 'node:crypto';
import { createServer } from 'node:http';
import { test } from 'node:test';
import { jobHandler } from '../supabase/functions/_shared/server.ts';
import { removeFiles } from '../supabase/functions/remove-files/files.ts';
import { sendWaiting } from '../supabase/functions/send-push/push.ts';

const { privateKey, publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });

async function run(rows, answers) {
  const sent = [], finished = [], keys = new Set();
  let waiting = rows, signIns = 0;
  const server = createServer(async (request, response) => {
    let body = '';
    for await (const chunk of request) body += chunk;
    const reply = (status, value) => {
      response.writeHead(status, { 'Content-Type': 'application/json' });
      response.end(value === undefined ? '' : JSON.stringify(value));
    };
    if (request.url === '/rest/v1/rpc/claim_push_batch') {
      keys.add(request.headers.apikey);
      reply(200, waiting);
      waiting = [];
    } else if (request.url === '/rest/v1/rpc/finish_push') {
      finished.push(JSON.parse(body));
      reply(204);
    } else if (request.url === '/token') {
      signIns++;
      const [head, claims, signature] = new URLSearchParams(body).get('assertion').split('.');
      const genuine = createVerify('RSA-SHA256').update(`${head}.${claims}`).verify(publicKey, signature, 'base64url');
      reply(genuine ? 200 : 401, { access_token: 'google-token' });
    } else if (request.url === '/v1/projects/demo/messages:send' && request.headers.authorization === 'Bearer google-token') {
      const { message } = JSON.parse(body);
      sent.push(message);
      const code = answers[message.fid] ?? 200;
      reply(code, code === 404 ? { error: { details: [{ errorCode: 'UNREGISTERED' }] } } : {});
    } else reply(500);
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const url = `http://127.0.0.1:${server.address().port}`;
  try {
    const counts = await sendWaiting({
      supabaseUrl: url, serviceKey: 'server-key', fcmUrl: url,
      account: { project_id: 'demo', client_email: 'push@demo.test', token_uri: url + '/token',
        private_key: privateKey.export({ type: 'pkcs8', format: 'pem' }) },
    });
    return { counts, sent, signIns, keys: [...keys], finished: Object.fromEntries(finished.map((f) => [f.p_notification_id, f])) };
  } finally {
    server.close();
  }
}

const row = (id, tokens, kind = 'confirmed') => ({
  notification_id: id, title: 'Order update', body: 'Your order is confirmed.', kind, order_id: 'order-1', tokens });

test('delivers, drops dead phones and keeps failures for later', async () => {
  const result = await run(
    [row('a', ['good']), row('b', ['dead', 'good']), row('c', ['busy']), row('d', ['busy', 'good']), row('e', ['bad']), row('f', [])],
    { dead: 404, busy: 503, bad: 400 });
  assert.deepEqual(result.counts, { sent: 3, gone: 1, retry: 2, refused: 1 });
  assert.deepEqual(Object.fromEntries(Object.entries(result.finished).map(([k, f]) => [k, f.p_done])),
    { a: true, b: true, c: false, d: true, e: true, f: true });
  assert.deepEqual(result.finished.b.p_dead_tokens, ['dead']);
  assert.deepEqual(result.finished.c.p_dead_tokens, []);
  assert.equal(result.signIns, 1);
  assert.deepEqual(result.keys, ['server-key']);
});

test('the push says what happened and which order to open', async () => {
  const { sent: [message] } = await run([row('a', ['good'], 'message')], {});
  assert.equal(message.notification.body, 'Your order is confirmed.');
  assert.deepEqual(message.data, { order_id: 'order-1', kind: 'message' });
  assert.equal(message.android.notification.tag, 'order-1:message');
});

test('nothing waiting means no Google sign-in', async () => {
  assert.equal((await run([], {})).signIns, 0);
});

test('files are removed bucket by bucket, and a failed bucket stays waiting', async () => {
  let waiting = [['a', '1'], ['b', '2'], ['a', '3']].map(([bucket_id, name]) => ({ bucket_id, name }));
  const finished = [];
  const server = createServer(async (request, response) => {
    let body = '';
    for await (const chunk of request) body += chunk;
    if (request.url.endsWith('claim_file_removals')) {
      response.end(JSON.stringify(waiting));
      waiting = [];
    } else if (request.url.endsWith('finish_file_removals')) {
      finished.push(JSON.parse(body));
      response.writeHead(204).end();
    } else {
      assert.equal(request.method, 'DELETE');
      response.writeHead(request.url === '/storage/v1/object/a' ? 200 : 500).end('[]');
    }
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  try {
    const counts = await removeFiles({ supabaseUrl: `http://127.0.0.1:${server.address().port}`, serviceKey: 'server-key' });
    assert.deepEqual(counts, { removed: 2, failed: 1 });
    assert.deepEqual(finished, [{ p_bucket_id: 'a', p_names: ['1', '3'] }]);
  } finally {
    server.close();
  }
});

test('a server function answers only callers with the secret', async () => {
  const env = { JOB_SECRET: 'right', SUPABASE_URL: 'x', SUPABASE_SERVICE_ROLE_KEY: 'y' };
  const call = async (settings, headers) =>
    (await jobHandler((name) => settings[name], async () => ({ ok: true }))(new Request('http://x', { method: 'POST', headers }))).status;
  assert.equal(await call(env, { 'x-job-secret': 'right' }), 200);
  assert.equal(await call(env, { 'x-job-secret': 'wrong' }), 401);
  assert.equal(await call(env, {}), 401);
  assert.equal(await call({ ...env, JOB_SECRET: undefined }, { 'x-job-secret': 'undefined' }), 401);
});
