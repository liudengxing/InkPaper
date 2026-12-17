'use strict';

const { createHmac, randomUUID, timingSafeEqual } = require('node:crypto');
const path = '/api/stat';
const action = 'inkpaper.retention.v1';
const fields = ['action', 'environment', 'issuedAt', 'mode', 'nonce', 'signature'];
const isHex = value => typeof value === 'string' && /^[0-9a-f]{64}$/.test(value);

function authenticate(payload, env) {
  const key = env.RETENTION_SIGNING_KEY;
  if (!isHex(key) || !/^[a-z0-9-]{1,80}$/.test(env.TARGET_ENV || '')) {
    throw Error('invalid maintenance configuration');
  }
  const data = ['POST', path, action, env.TARGET_ENV, payload.mode,
    payload.issuedAt, payload.nonce].join('\n');
  return createHmac('sha256', Buffer.from(key, 'hex')).update(data).digest();
}

function sign(env, now = Date.now()) {
  if (!['probe', 'live'].includes(env.PURGE_MODE)) throw Error('invalid mode');
  const payload = { action, environment: env.TARGET_ENV, mode: env.PURGE_MODE,
    issuedAt: Math.floor(now / 1000), nonce: randomUUID() };
  return { ...payload, signature: authenticate(payload, env).toString('hex') };
}

function verify(payload, env, now = Date.now()) {
  if (!payload || typeof payload !== 'object' || Array.isArray(payload) ||
      Object.keys(payload).sort().join(',') !== fields.join(',') ||
      payload.action !== action || payload.environment !== env.TARGET_ENV ||
      !['probe', 'live'].includes(payload.mode) || payload.mode !== env.RETENTION_MODE ||
      !Number.isSafeInteger(payload.issuedAt) ||
      Math.abs(Math.floor(now / 1000) - payload.issuedAt) > 60 ||
      typeof payload.nonce !== 'string' ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(payload.nonce) ||
      !isHex(payload.signature)) return false;
  return timingSafeEqual(authenticate(payload, env), Buffer.from(payload.signature, 'hex'));
}

function validReceipt(row) {
  return row && ['done', 'already_done'].includes(row.status) &&
    typeof row.backlog === 'boolean' && Number.isInteger(row.batches) &&
    row.batches >= 1 && row.batches <= 5 &&
    [row.installations, row.active].every(n => Number.isInteger(n) && n >= 0 && n <= 1000 * row.batches);
}

module.exports = { action, path, sign, verify, validReceipt };
