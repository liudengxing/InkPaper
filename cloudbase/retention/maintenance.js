'use strict';

// Adapter for stat-ingest. Call after its body parsing / size guard, before
// event normalization. A null result means the original request is untouched.
const { action, verify, validReceipt } = require('./protocol');

async function maintenance(body, env, rpc) {
  if (!body || body.action !== action) return null;
  try {
    if (!verify(body, env)) return { ok: false, code: 'DENIED' };
    if (body.mode === 'probe') return { ok: true, mode: 'probe', rpcCalls: 0 };
    const reply = await rpc('analytics_run_retention', {
      p_nonce: body.nonce, p_issued_at: body.issuedAt,
    });
    if (reply?.error) return { ok: false, code: 'RPC_REFUSED' };
    if (!Array.isArray(reply?.data) || reply.data.length !== 1 ||
        !validReceipt(reply.data[0])) return { ok: false, code: 'BAD_RECEIPT' };
    const { status, installations, active, batches, backlog } = reply.data[0];
    return { ok: true, mode: 'live', status, installations, active, batches, backlog };
  } catch {
    return { ok: false, code: 'UNAVAILABLE' };
  }
}

module.exports = { maintenance };
