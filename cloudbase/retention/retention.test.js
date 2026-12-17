'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { randomBytes } = require('node:crypto');
const { run } = require('./index');
const { sign, verify } = require('./protocol');
const { maintenance } = require('./maintenance');

const timer = { Type: 'Timer', TriggerName: 'inkpaper-purge-hourly' };
function settings(mode) {
  return {
    TARGET_ENV: 'isolated-test',
    RETENTION_STAGE: 'qa',
    RETENTION_QA_HOST: 'isolated-test-123.ap-shanghai.app.tcloudbase.com',
    PURGE_MODE: mode, RETENTION_MODE: mode,
    RETENTION_SIGNING_KEY: randomBytes(32).toString('hex'),
  };
}
const receipt = { status: 'done', installations: 2, active: 4, batches: 1, backlog: false };

test('dry stays offline and rejects other triggers', async () => {
  const env = settings('dry');
  delete env.RETENTION_SIGNING_KEY;
  const offline = () => assert.fail('unexpected network request');
  assert.deepEqual(await run(timer, env, offline), { mode: 'dry', rpcCalls: 0 });
  await assert.rejects(run({}, env, offline), /invalid timer/);
});

test('normal events pass through, invalid commands never call the database', async () => {
  const env = settings('live');
  let calls = 0;
  const rpc = async () => { calls++; };
  for (const body of [{ event_type: 'install' }, { events: [] }, [{ event_type: 'active' }]]) {
    assert.equal(await maintenance(body, env, rpc), null);
  }
  const cmd = sign(env);
  for (const bad of [sign(settings('live')), sign(env, Date.now() - 121000),
    sign(env, Date.now() + 121000), { ...cmd, mode: 'probe' }, { ...cmd, limit: 500 },
    { ...cmd, environment: 'other' }, { ...cmd, nonce: 'invalid' },
    { ...cmd, issuedAt: cmd.issuedAt + 1 }, { ...cmd, signature: '' }]) {
    assert.equal(verify(bad, env), false);
    assert.equal((await maintenance(bad, env, rpc)).code, 'DENIED');
  }
  assert.equal(calls, 0);
});

test('mock transport exercises probe and live without external requests', async () => {
  for (const mode of ['probe', 'live']) {
    const env = settings(mode);
    const calls = [];
    const result = await run(timer, env, async (url, options) => {
      assert.equal(options.redirect, 'error');
      assert.equal(options.method, 'POST');
      assert.equal(new URL(url).hostname, env.RETENTION_QA_HOST);
      assert.equal(new URL(url).pathname, '/api/stat');
      const body = JSON.parse(options.body);
      const value = await maintenance(body, env, async (name, params) => {
        calls.push(name);
        assert.deepEqual(params, { p_nonce: body.nonce, p_issued_at: body.issuedAt });
        return { data: [receipt] };
      });
      return { ok: true, json: async () => value };
    });
    assert.deepEqual(calls, mode === 'probe' ? [] : ['analytics_run_retention']);
    assert.deepEqual(result, mode === 'probe' ? { mode, rpcCalls: 0 } : { mode, ...receipt });
  }
});

test('unknown replies and missing configuration fail closed', async () => {
  const env = settings('live');
  const wrong = async () => ({ ok: true, json: async () => ({ ok: true, accepted: 1 }) });
  await assert.rejects(run(timer, env, wrong), /invalid reply/);
  const cmd = sign(env);
  const invalid = await maintenance(cmd, env, async () => ({ data: [{ ...receipt, active: -1 }] }));
  assert.equal(invalid.code, 'BAD_RECEIPT');
  delete env.RETENTION_SIGNING_KEY;
  await assert.rejects(run(timer, env, wrong), /configuration/);
});

test('QA refuses the production host and unconfigured destinations', async () => {
  const env = settings('live');
  const offline = () => assert.fail('unexpected network request');
  for (const host of [undefined, 'example.org',
    'central-barracuda-d5daen37f78d46-1300216280.ap-shanghai.app.tcloudbase.com']) {
    await assert.rejects(run(timer, { ...env, RETENTION_QA_HOST: host }, offline),
      /invalid deployment target/);
  }
});
