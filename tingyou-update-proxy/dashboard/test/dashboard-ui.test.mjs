import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { spawnSync } from 'node:child_process';

const read = file => readFileSync(new URL('../src/' + file, import.meta.url), 'utf8');
const page = '<!doctype html><html lang="zh-CN"><meta charset="utf-8">' +
  '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; style-src \'unsafe-inline\'; script-src \'unsafe-inline\'">' +
  '<style>' + read('dashboard.css') + read('auth.css') + '</style>' +
  '<main id="dashboard">' + read('dashboard.html') + '</main><script type="module">' +
  read('dashboard.js') + '\n' + String.raw`
  const main = document.getElementById('dashboard');
  const el = id => document.getElementById(id);
  const click = sel => document.querySelector(sel).click();
  const check = (condition, detail) => { if (!condition) throw new Error(detail); };
  const tick = () => new Promise(resolve => setTimeout(resolve, 1));
  const layout = () => check(document.documentElement.scrollWidth <= document.documentElement.clientWidth, 'layout overflow');
  (async () => {
    check(innerWidth === Number(window.name), 'unexpected viewport: ' + innerWidth);
    const d = '2027-01-07';
    const stats = {
      todayDate: d, dau: 8, newDevices: 5, totalDevices: 47, active7d: 36, latestVersion: 'v2.7.4',
      deviceStatsSince: '2026-12-18', days: { [d]: 134 },
      deviceTrend: Array.from({ length: 7 }, (_, i) => ({ date: '2027-01-0' + (i + 1), active: i+2, newDevices: 1 })),
      usage: { days: { [d]: { sourcePlays: { tingyou: 40, bili: 15, qingting: 1 }, networkFailures: 6,
        playFailures: { NETWORK: 2 }, networkFailureReasons: { timeout: 6 } } }, versions: { '2.7.3': 10 } }
    };
    let calls = 0;
    const controller = new AbortController();
    mountDashboard({ signal: controller.signal, fetchStats: async () => {
      calls++;
      if (calls === 3) throw new Error('fixture failure');
      return stats;
    } });
    await tick();
    const values = () => [...main.querySelectorAll('.numbers strong')].map(node => node.textContent).join(',');
    check(calls === 1 && values() === '8,5,36,47', 'auto fetch');
    check(main.querySelectorAll('.column').length === 7, 'daily chart');
    check(main.querySelector('.rail i').offsetWidth > 0, 'source bar');
    check(!main.innerText.includes('收听时长') && !main.innerText.includes('示例'), 'sample contamination');
    const columns = getComputedStyle(main.querySelector('.numbers')).gridTemplateColumns.split(' ').length;
    check(columns === (innerWidth <= 760 ? 2 : 4), 'column count');
    layout();
    click('[data-go="versions"]');
    check(main.querySelector('.rail i').offsetWidth > 0, 'version bar');
    layout();
    click('[data-tab="errors"]');
    check(main.innerText.includes('超时'), 'diagnostics');
    layout();
    click('[data-tab="summary"]');
    click('#importBtn');
    el('jsonInput').value = JSON.stringify({ stats: {todayDate: d, dau: 1}, listening: {todayMs: 9999} });
    el('importForm').requestSubmit();
    await tick();
    check(values() === '1,—,—,—' && main.innerText.includes('离线数据'), 'import isolated');
    click('#fetchBtn');
    await tick();
    check(calls === 2 && values() === '8,5,36,47' && !main.innerText.includes('离线数据'), 'refresh');
    click('#fetchBtn');
    await tick();
    check(values() === '8,5,36,47' && el('status').textContent.includes('失败'), 'retain on error');
    controller.abort();
    check(el('results').childElementCount === 0, 'logout');
    parent.document.body.setAttribute('data-result', 'passed');
  })().catch(e => parent.document.body.setAttribute('data-result', e.message));
</script></html>`;

for (const width of [360, 760, 800, 1200]) {
  test('dashboard renders, refreshes and cleans up at ' + width + 'px', t => {
    const dir = mkdtempSync(join(tmpdir(), 'device-dashboard-'));
    t.after(() => rmSync(dir, { recursive: true, force: true }));
    const file = join(dir, 'page.html');
    // Chrome may clamp the outer window on narrow screens. Give the dashboard
    // its own CSS viewport and verify the actual width in the frame.
    const srcdoc = page.replaceAll('&', '&amp;').replaceAll('"', '&quot;');
    writeFileSync(file, '<!doctype html><meta charset="utf-8"><body>' +
      '<iframe name="' + width + '" width="' + width + '" height="950" srcdoc="' + srcdoc + '"></iframe>');
    const run = spawnSync('google-chrome', [
      '--headless', '--disable-background-networking', '--no-first-run', '--disable-gpu',
      '--user-data-dir=' + join(dir, 'browser'), '--window-size=1360,1050',
      '--virtual-time-budget=3000', '--dump-dom', pathToFileURL(file).href
    ], { encoding: 'utf8', timeout: 15000 });
    assert.equal(run.status, 0, run.error?.message || run.stderr?.slice(-400));
    assert.equal(run.stdout.match(/<body[^>]*data-result="([^"]+)"/)?.[1], 'passed');
  });
}
