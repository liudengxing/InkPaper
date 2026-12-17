'use strict';

// Candidate SCF package: index.js + protocol.js, Node.js 20+, no DB credential.
const { path, sign, validReceipt } = require('./protocol');
const target = 'central-barracuda-d5daen37f78d46';
const productionHost = target + '-1300216280.ap-shanghai.app.tcloudbase.com';

function endpoint(env) {
  if (env.RETENTION_STAGE === 'production' && env.TARGET_ENV === target) {
    return 'https://' + productionHost + path;
  }
  const host = env.RETENTION_QA_HOST;
  if (env.RETENTION_STAGE !== 'qa' || env.TARGET_ENV === target ||
      typeof host !== 'string' || !host.startsWith(env.TARGET_ENV + '-') ||
      host === productionHost || host.startsWith(target + '-') ||
      !/^[a-z0-9-]+-[0-9]+[.]ap-[a-z-]+[.]app[.]tcloudbase[.]com$/.test(host)) {
    throw Error('invalid deployment target');
  }
  return 'https://' + host + path;
}

async function run(event, env, send) {
  if (event?.Type !== 'Timer' || event.TriggerName !== 'inkpaper-purge-hourly' ||
      !env.TARGET_ENV) throw Error('invalid timer or target');
  if (env.PURGE_MODE === 'dry' && env.TARGET_ENV === target && !env.RETENTION_STAGE) {
    return { mode: 'dry', rpcCalls: 0 };
  }
  const url = endpoint(env);
  if (env.PURGE_MODE === 'dry') return { mode: 'dry', rpcCalls: 0 };
  const body = sign(env);
  const response = await send(url, {
    method: 'POST', redirect: 'error', signal: AbortSignal.timeout(15000),
    headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
  });
  if (!response.ok) throw Error('gateway refused');
  const result = await response.json();
  if (result?.ok !== true || result.mode !== body.mode) {
    const safe = ['DENIED', 'RPC_REFUSED', 'BAD_RECEIPT', 'UNAVAILABLE'];
    throw Error(safe.includes(result?.code) ? result.code : 'invalid reply');
  }
  if (body.mode === 'probe') {
    if (result.rpcCalls !== 0) throw Error('unexpected probe');
    return { mode: 'probe', rpcCalls: 0 };
  }
  if (!validReceipt(result)) throw Error('invalid receipt');
  const { status, installations, active, batches, backlog } = result;
  return { mode: 'live', status, installations, active, batches, backlog };
}

exports.run = run;
exports.main_handler = async event => {
  let result;
  try {
    result = await run(event, process.env, fetch);
  } catch (error) {
    const allowed = ['DENIED', 'RPC_REFUSED', 'BAD_RECEIPT', 'UNAVAILABLE', 'invalid reply',
      'invalid deployment target', 'invalid mode', 'invalid timer or target',
      'invalid maintenance configuration', 'invalid receipt', 'gateway refused'];
    const reason = allowed.includes(error?.message) ? error.message : 'transport failure';
    throw Error('InkPaper retention failed: ' + reason);
  }
  console.log(JSON.stringify({ job: 'inkpaper-retention', ...result }));
  if (result.backlog) throw Error('Expired records remain; review retention backlog');
  return result;
};
