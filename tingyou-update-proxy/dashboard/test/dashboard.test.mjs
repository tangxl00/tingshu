import { test } from 'node:test'
import assert from 'node:assert/strict'
import { overview, parseImport } from '../src/dashboard.js'

// The server's Beijing date anchors each fixture, regardless of the runner's date or time zone.
const todayDate = '2027-01-03'
const days = ['2026-12-28', '2026-12-29', '2026-12-30', '2026-12-31', '2027-01-01', '2027-01-02', todayDate]
const deviceTrend = days.map((date, i) => ({ date, active: i + 2, newDevices: i === 6 ? 3 : 1 }))

test('overview uses the server’s distinct device counts, not request totals or summed daily counts', () => {
  const model = overview({
    todayDate, today: 73, total: 1200, dau: 8, newDevices: 3, totalDevices: 44,
    deviceStatsSince: '2026-12-08', active7d: 19, deviceTrend
  })
  assert.equal(model.day, todayDate)
  assert.equal(model.dau, 8)
  assert.equal(model.newDevices, 3)
  assert.equal(model.returning, 5)
  assert.equal(model.totalDevices, 44)
  assert.equal(model.active7d, 19)
  assert.deepEqual(model.trend, deviceTrend)
})

test('legacy responses leave absent metrics unavailable, even when sample listening data or device arrays exist', () => {
  const model = overview({
    todayDate, dau: 4, today: 103, days: { [todayDate]: 103 },
    listening: { todayMs: 5400000, totalMs: 9999999 },
    usage: { days: { [todayDate]: { devices: ['sample-one', 'sample-two'] } } }
  })
  assert.equal(model.dau, 4)
  for (const key of ['totalDevices', 'newDevices', 'returning', 'active7d', 'plays', 'failures', 'network']) {
    assert.equal(model[key], null, key)
  }
  assert.deepEqual(model.trend, [])
  assert.deepEqual(model.sources, [])
  assert.deepEqual(model.versions, [])
  assert.ok(!JSON.stringify(model).includes('sample-one'))
  assert.ok(!Object.hasOwn(model, 'listening'))
})

test('missing usage fields are independent from explicit zeros in a partial response', () => {
  const metrics = day => {
    const m = overview({ todayDate, dau: 1, usage: { days: { [todayDate]: day } } })
    return [m.plays, m.failures, m.network]
  }
  assert.deepEqual(metrics({ sourcePlays: { bili: 3 } }), [3, null, null])
  assert.deepEqual(metrics({ playFailures: {}, networkFailures: 0 }), [null, 0, 0])
  assert.deepEqual(metrics({ sourcePlays: {}, networkFailures: null }), [0, null, null])
})

test('observed zeros remain distinct from an incomplete seven-day window', () => {
  const model = overview({
    todayDate, dau: 0, newDevices: 0, totalDevices: 0, active7d: null,
    deviceStatsSince: '2027-01-02', deviceTrend: []
  })
  for (const key of ['dau', 'newDevices', 'totalDevices', 'returning']) assert.equal(model[key], 0, key)
  assert.equal(model.active7d, null)
  assert.deepEqual(model.trend, [])
})

test('usage totals include exactly seven calendar days across the year boundary and show short source names', () => {
  const outside = { sourcePlays: { bili: 200 }, networkFailures: 500, playFailures: { NETWORK: 100 } }
  const model = overview({
    todayDate, dau: 2, usage: {
      days: {
        '2026-12-27': outside,
        '2026-12-28': { sourcePlays: { tingyou: 6 }, networkFailures: 2, playFailures: { NETWORK: 1 } },
        '2026-12-31': { sourcePlays: { qingting: 3 }, networkFailures: 0, playFailures: { PAID: 2 } },
        [todayDate]: { sourcePlays: { tingyou: 1, qingting: 2 }, networkFailures: 4, playFailures: { NETWORK: 2, PLAYBACK: 3 } },
        '2027-01-04': outside
      },
      versions: { '2.7.3': 5, '2.7.4': 11 }
    }
  })
  assert.equal(model.plays, 12)
  assert.equal(model.network, 6)
  assert.equal(model.failures, 8)
  assert.deepEqual(Object.fromEntries(model.sources.map(s => [s.name, s.value])), { '听友': 7, '蜻蜓': 5 })
  assert.deepEqual(Object.fromEntries(model.versions.map(v => [v.name.replace(/^v/, ''), v.value])), { '2.7.3': 5, '2.7.4': 11 })
})

test('import accepts a raw response or a stats wrapper without copying sample listening history', () => {
  const stats = Object.freeze({ todayDate, dau: 0, newDevices: 0, totalDevices: 12, error: null })
  const wrapper = { stats, listening: { todayMs: 5400000, streakDays: 7 } }
  assert.strictEqual(parseImport(stats), stats)
  assert.strictEqual(parseImport(wrapper), stats)
  assert.deepEqual(overview(parseImport(wrapper)), overview(stats))
})

test('import rejects unusable dates, absent statistics and degraded service responses', () => {
  const stats = { todayDate, dau: 4, totalDevices: 12 }
  for (const invalid of [
    null, [], { listening: { totalMs: 100 } }, { todayDate }, { dau: 4 },
    { ...stats, todayDate: '2027-02-29' }, { ...stats, todayDate: '03/01/2027' },
    { ...stats, degraded: true }, { ...stats, error: 'service unavailable' }
  ]) {
    assert.throws(() => parseImport(invalid))
    assert.throws(() => parseImport({ stats: invalid }))
  }
})
