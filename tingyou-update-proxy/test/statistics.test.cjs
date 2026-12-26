'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const https = require('node:https');
const { createHash } = require('node:crypto');
const { createProxyServer } = require('../server.js');

// Synthetic application UUIDs. Preserve the original spelling of existing iOS IDs.
const legacy = '12345678-1234-4321-9876-abcdef123456';
const alias = '54321098-3210-8765-abcd-000011112222';
const other = 'D0D1E2F3-4567-4ABC-B123-456789ABCDEF';
const reset = '13579abc-4567-4dea-8421-555566667777';
const digest = id => createHash('sha256').update(id).digest('hex').slice(0, 16);
const statsFile = 'proxy-count.json';
const usageFile = 'usage-stats.json';
const repository = 'tangxl00/mock-private';
const privateRepo = { full_name: repository, private: true, visibility: 'private' };
const publicRepo = { ...privateRepo, private: false, visibility: 'public' };
const metadataPath = '/repos/' + repository;
const releasePath = '/repos/tangxl00/tingshu/releases/latest';
const indexPath = '/repos/tangxl00/tingshu/contents/stats/ytysxs_index.txt?ref=proxy-stats';

// The only upstream is an in-memory GitHub contents API, including optimistic writes.
function fixture(t, { repo = repository, token = 'mock-stats', metadata = () => [200, privateRepo] } = {}) {
  let clock = Date.parse('2026-12-31T15:59:00Z');
  const files = new Map();
  const races = new Map();
  const calls = [];
  let revision = 0;
  function save(name, value) {
    files.set(name, { sha: String(++revision), value });
  }
  function respond(url, options, payload) {
    const method = options.method || 'GET';
    const path = url.pathname + url.search;
    const isPublic = path === releasePath || path === indexPath;
    const expected = isPublic ? 'Bearer mock-release' : 'Bearer mock-stats';
    const auth = options.headers?.Authorization ?? options.headers?.authorization;
    calls.push({ path, method });
    if (url.origin !== 'https://api.github.com' || auth !== expected) return [403, {}];
    if (path === releasePath) return [200, { tag_name: 'v2.7.4', assets: [] }];
    if (path === indexPath) {
      return [200, { sha: 'index', content: Buffer.from('1|sample\n'.repeat(50)).toString('base64') }];
    }
    if (path === metadataPath && method === 'GET') return metadata();
    const name = path.split('/').pop();
    if (![statsFile, usageFile].includes(name) ||
        path !== metadataPath + '/contents/stats/' + name || payload?.branch !== undefined) return [400, {}];
    if (method === 'GET') {
      const file = files.get(name);
      if (!file) return [404, {}];
      const content = Buffer.from(JSON.stringify(file.value)).toString('base64');
      return [200, { sha: file.sha, content }];
    }
    if (method !== 'PUT') return [405, {}];
    if (races.has(name)) {
      // A second process committed its own increment after this process read the file.
      const next = structuredClone(files.get(name).value);
      races.get(name)(next);
      races.delete(name);
      save(name, next);
    }
    if (payload.sha !== files.get(name)?.sha) return [409, { message: 'stale revision' }];
    save(name, JSON.parse(Buffer.from(payload.content, 'base64').toString('utf8')));
    return [200, { content: { sha: files.get(name).sha } }];
  }
  function request(url, options, callback) {
    const req = new EventEmitter();
    let body = '';
    req.setTimeout = () => req;
    req.write = chunk => { body += chunk; };
    req.end = () => queueMicrotask(() => {
      const [code, data] = respond(new URL(url), options, body && JSON.parse(body));
      const res = new EventEmitter();
      res.statusCode = code;
      callback(res);
      res.emit('data', Buffer.from(JSON.stringify(data)));
      res.emit('end');
    });
    return req;
  }
  t.mock.method(Date, 'now', () => clock);
  t.mock.method(https, 'request', request);
  t.mock.method(https, 'get', (...args) => {
    const req = request(...args);
    req.end();
    return req;
  });

  // Only synthetic settings are visible to the proxy, even during asynchronous writes.
  const env = process.env;
  t.after(() => { process.env = env; });
  process.env = { GITHUB_TOKEN: 'mock-release', STATS_REPOSITORY: repo, STATS_GITHUB_TOKEN: token };
  delete require.cache[require.resolve('../index.js')];
  const { main } = require('../index.js');
  async function invoke(event) {
    const response = await main(event);
    assert.equal(response.statusCode, 200);
    return JSON.parse(response.body);
  }
  return {
    calls,
    index: () => invoke({ path: '/ytysxs-index' }),
    at: utc => { clock = Date.parse(utc); },
    stored: name => files.get(name)?.value,
    race: (name, mutate) => races.set(name, mutate),
    stats: () => invoke({ path: '/stats' }),
    usage: async () => (await invoke({ path: '/usage' })).usage,
    latest: (deviceId, deviceAlias) => invoke({ path: '/latest', deviceId, deviceAlias }),
    report: (id, migration, data = { sourcePlays: { tingyou: 1 } }) => invoke({
      path: '/usage', httpMethod: 'POST', body: JSON.stringify(data),
      headers: { 'User-Agent': 'TingYou/2.7.4', 'X-Device-Id': id, 'X-Device-Alias': migration },
    }),
  };
}

test('release and audio index stay public while both statistics files use the private default branch', async t => {
  const f = fixture(t);
  assert.equal((await f.latest(legacy)).tag_name, 'v2.7.4');
  assert.equal((await f.index()).count, 50);
  await f.report(legacy);
  const stats = await f.stats();
  assert.equal(stats.totalDevices, 1);
  assert.equal(stats.usage.versions['2.7.4'], 1);
  for (const file of [statsFile, usageFile]) {
    const calls = f.calls.filter(c => c.path === metadataPath + '/contents/stats/' + file);
    assert.deepEqual(calls.map(c => c.method), ['GET', 'PUT', 'GET']);
  }
});

for (const [scenario, config] of [
  ['missing repository', { repo: '' }],
  ['missing token', { token: '' }],
  ['public repository', { metadata: () => [200, publicRepo] }],
  ['inconsistent privacy flags', { metadata: () => [200, { ...privateRepo, private: false }] }],
  ['missing visibility', { metadata: () => [200, { full_name: repository, private: true }] }],
  ['mismatched repository', { metadata: () => [200, { ...privateRepo, full_name: 'tangxl00/another' }] }],
  ['metadata access denied', { metadata: () => [403, {}] }],
  ['metadata unavailable', { metadata: () => [404, {}] }],
]) {
  test('no statistics file access when storage is unverified: ' + scenario, async t => {
    const f = fixture(t, config);
    assert.equal((await f.latest(legacy)).tag_name, 'v2.7.4');
    await f.report(legacy);
    assert.equal((await f.stats()).degraded, true);
    assert.ok((await f.usage()).error);
    assert.ok(f.calls.every(c => c.method === 'GET' && [releasePath, metadataPath].includes(c.path)));
  });
}

for (const file of [statsFile, usageFile]) {
  test('a repository becoming public after the read blocks the write to ' + file, async t => {
    let checks = 0;
    const f = fixture(t, { metadata: () => [200, ++checks === 1 ? privateRepo : publicRepo] });
    if (file === statsFile) {
      await f.latest(legacy);
      assert.equal((await f.stats()).degraded, true);
    } else {
      await f.report(legacy);
      assert.ok((await f.usage()).error);
    }
    assert.deepEqual(f.calls.filter(c => c.path.includes('/contents/')), [
      { method: 'GET', path: metadataPath + '/contents/stats/' + file }
    ]);
    assert.equal(f.stored(file), undefined);
  });
}

test('update checks still work without a device header; invalid aliases cannot merge two random IDs', async t => {
  const f = fixture(t);
  const release = await f.latest();
  assert.equal(release.tag_name, 'v2.7.4');
  assert.equal(Object.hasOwn(release, 'update_policy'), false);
  const empty = await f.stats();
  assert.equal(empty.totalDevices, 0);
  assert.equal(empty.dau, 0);
  assert.equal(empty.active7d, null);
  await f.latest(other);
  await f.latest(legacy);
  await f.latest(legacy, other);
  const stats = await f.stats();
  assert.equal(stats.totalDevices, 2);
  assert.equal(stats.dau, 2);
  assert.equal(stats.newDevices, 2);
  assert.ok(f.stored(statsFile).knownDevices.includes(digest(other)));
});

test('upgrade, repeated checks, reinstall and explicit reset follow Beijing calendar days', async t => {
  const f = fixture(t);
  await f.latest(legacy);
  await f.report(legacy);
  const first = await f.stats();
  assert.equal(first.deviceStatsSince, '2026-12-31');
  assert.equal(first.active7d, null);
  assert.equal(first.newDevices, 1);
  assert.ok(Date.parse(first.updatedAt));
  assert.ok(Date.parse(first.usage.updatedAt));

  f.at('2026-12-31T16:00:00Z');
  await f.latest(legacy, alias);
  await f.latest(legacy, alias);
  await f.report(legacy, alias);
  await f.latest(alias);
  await f.report(alias);
  const after = await f.stats();
  assert.equal(after.todayDate, '2027-01-01');
  assert.equal(after.dau, 1);
  assert.equal(after.totalDevices, 1);
  assert.equal(after.newDevices, 0);
  assert.equal(after.active7d, null);
  assert.deepEqual(f.stored(statsFile).devices['2026-12-31'], [digest(alias)]);
  assert.deepEqual(f.stored(usageFile).days['2026-12-31'].devices, [digest(alias)]);
  const usage = await f.usage();
  assert.equal(usage.days['2027-01-01'].deviceCount, 1);
  assert.equal(usage.days['2027-01-01'].sourcePlays.tingyou, 2);
  assert.equal(usage.versions['2.7.4'], 3);
  for (const id of [legacy, alias]) {
    const stored = JSON.stringify([f.stored(statsFile), f.stored(usageFile)]);
    assert.ok(!stored.includes(id), 'UUIDs must never be persisted');
    const visible = JSON.stringify([after, usage]);
    assert.ok(!visible.includes(id) && !visible.includes(digest(id)), 'only aggregates may leave the API');
  }

  await f.latest(reset);
  assert.equal((await f.stats()).newDevices, 1);
  f.at('2027-01-05T16:05:00Z');
  await f.latest(alias);
  const week = await f.stats();
  assert.equal(week.active7d, 2);
  assert.equal(week.totalDevices, 2);
  assert.equal(week.deviceTrend.length, 7);
  assert.deepEqual(week.deviceTrend[0], { date: '2026-12-31', active: 1, newDevices: 1 });
  assert.deepEqual(week.deviceTrend[1], { date: '2027-01-01', active: 2, newDevices: 1 });
  assert.deepEqual(week.deviceTrend[2], { date: '2027-01-02', active: 0, newDevices: 0 });
  assert.deepEqual(week.deviceTrend[6], { date: '2027-01-06', active: 1, newDevices: 0 });
  f.at('2027-01-07T16:01:00Z');
  assert.equal((await f.stats()).active7d, 1);
});

test('late migration merges two previously counted devices and keeps the earliest first-seen date', async t => {
  const f = fixture(t);
  await f.latest(legacy);
  await f.stats();
  f.at('2026-12-31T16:05:00Z');
  await f.latest(alias);
  await f.latest(legacy);
  assert.equal((await f.stats()).totalDevices, 2);
  await f.latest(legacy, alias);
  const stats = await f.stats();
  assert.equal(stats.totalDevices, 1);
  assert.equal(stats.dau, 1);
  assert.equal(stats.newDevices, 0);
  assert.equal(stats.deviceTrend.find(d => d.date === '2026-12-31').newDevices, 1);
  assert.equal(stats.deviceTrend.find(d => d.date === '2027-01-01').newDevices, 0);
});

test('conflicting writes reload the latest revision and apply each pending increment once', async t => {
  const f = fixture(t);
  await f.latest(legacy);
  await f.report(legacy);
  const { todayDate: day } = await f.stats();

  f.race(statsFile, data => {
    data.total += 4;
    data.days[day] += 4;
  });
  f.race(usageFile, data => { data.days[day].sourcePlays.tingyou += 4; });
  await f.latest(legacy, alias);
  await f.report(legacy, alias);
  const after = await f.stats();
  assert.equal(after.total, 6);
  assert.equal(after.today, 6);
  assert.equal(after.dau, 1);
  assert.equal(after.usage.days[day].sourcePlays.tingyou, 6);
  assert.equal(f.stored(statsFile).total, 6);
  assert.equal(f.stored(usageFile).days[day].sourcePlays.tingyou, 6);
});

// Dispatch directly to the HTTP handler. No ports are opened.
test('HTTP bridge forwards both migration headers and keeps dashboard reads authenticated', async () => {
  const events = [];
  const server = createProxyServer({
    verify: async () => 401,
    main: async event => {
      events.push(event);
      return { statusCode: 200, body: '{}' };
    },
  });
  function send(method, url) {
    return new Promise(resolve => {
      const req = Object.assign(new EventEmitter(), {
        method, url, headers: { 'x-device-id': legacy, 'x-device-alias': alias },
      });
      const res = {
        writeHead(status) { this.status = status; },
        end() { resolve(this.status); },
      };
      server.emit('request', req, res);
      if (method === 'POST') req.emit('data', Buffer.from('{}'));
      req.emit('end');
    });
  }
  assert.equal(await send('GET', '/latest'), 200);
  assert.equal(events[0].deviceId, legacy);
  assert.equal(events[0].deviceAlias, alias);
  assert.equal(await send('POST', '/usage'), 200);
  assert.equal(events[1].headers['X-Device-Id'], legacy);
  assert.equal(events[1].headers['X-Device-Alias'], alias);
  assert.equal(await send('GET', '/usage'), 401);
  assert.equal(await send('GET', '/stats'), 401);
  assert.equal(events.length, 2);
});

test('no ID skips telemetry and custom fields never become dimensions', async t => {
  const f = fixture(t);
  await f.report('', alias);
  assert.deepEqual((await f.usage()).days, {});
  await f.report(legacy, null, {
    sourcePlays: { privateLabel: 3, tingyou: 1, bili: -5 },
    networkFailureSources: { arbitraryLabel: 1 },
    networkFailures: 1, title: 'sampleTitle', devices: ['suppliedDevice']
  });
  const usage = await f.usage();
  assert.deepEqual(usage.days['2026-12-31'].sourcePlays, { other: 3, tingyou: 1 });
  assert.equal(usage.days['2026-12-31'].networkFailureSources.other, 1);
  assert.doesNotMatch(JSON.stringify(f.stored(usageFile)), /privateLabel|arbitraryLabel|sampleTitle|suppliedDevice/);
});
