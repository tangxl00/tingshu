'use strict';

// 腾讯云 SCF HTTP 函数入口：把 index.main 包装成常驻 HTTP 服务。
// 监听 9000 端口（由 scf_bootstrap 设置 PORT），GET /latest 返回更新信息。
const http = require('http');
const dashboardOrigin = 'https://tingshu-d2gjera4688800c8e-1519991450.tcloudbaseapp.com';

const PORT = parseInt(process.env.PORT || '9000', 10);

function send(res, resp) {
  res.writeHead(resp.statusCode || 200, resp.headers || {});
  res.end(resp.body || '');
}

const privateHeaders = {
  'Access-Control-Allow-Origin': dashboardOrigin,
  'Access-Control-Allow-Methods': 'GET, OPTIONS',
  'Access-Control-Allow-Headers': 'Authorization',
  'Cache-Control': 'private, no-store',
  'Content-Type': 'application/json; charset=utf-8',
  'Vary': 'Origin'
};

async function readDashboard(req, res, path, main, verify) {
  try {
    const status = await verify(req.headers.authorization);
    if (status !== 200) {
      const code = [401, 403].includes(status) ? status : 503;
      res.writeHead(code, privateHeaders);
      return res.end(JSON.stringify({ error: http.STATUS_CODES[code] }));
    }
    // The data handler receives only the route, never the caller's credentials.
    const resp = await main({ path });
    return send(res, { ...resp, headers: { ...resp.headers, ...privateHeaders } });
  } catch {
    res.writeHead(503, privateHeaders);
    res.end(JSON.stringify({ error: 'Service Unavailable' }));
  }
}

exports.createProxyServer = function createProxyServer({
  main = require('./index').main, verify = require('./verify').verify
} = {}) {
  return http.createServer(async (req, res) => {
    const url = (req.url || '').split('?')[0];
    const isStats = url === '/stats' || url === '/stats/';
    const isUsage = url === '/usage' || url === '/usage/';
    const isPrivateUsage = url === '/v2/usage' || url === '/v2/usage/';
    // New clients use distinct headers so a legacy deployment cannot store
    // their identifiers in the public statistics branch. Keep each pair intact.
    const privateHeadersOnly = isPrivateUsage || 'x-private-device-id' in req.headers;
    const deviceId = req.headers[privateHeadersOnly ? 'x-private-device-id' : 'x-device-id'] || '';
    const deviceAlias = req.headers[privateHeadersOnly ? 'x-private-device-alias' : 'x-device-alias'] || '';

    if (req.method === 'GET' && (isStats || isUsage)) {
      return readDashboard(req, res, url, main, verify);
    }

    if (req.method === 'OPTIONS') {
      if (isStats || (isUsage && req.headers['access-control-request-method'] !== 'POST')) {
        res.writeHead(204, privateHeaders);
        return res.end();
      }
      res.writeHead(204, {
        'Access-Control-Allow-Origin': '*',
        'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
        'Access-Control-Allow-Headers': '*'
      });
      return res.end();
    }

    if (req.method === 'GET' && (url === '/latest' || url === '/' || url === '/ytysxs-index' || url === '/ytysxs-index/')) {
      try {
        // v2.4.4：透传匿名设备标识给 index.main，仅 /latest 会用于去重统计。
        const resp = await main(url.startsWith('/ytysxs-index') ? { path: url } : { path: url, deviceId, deviceAlias });
        return send(res, resp);
      } catch (e) {
        return send(res, {
          statusCode: 500,
          headers: { 'Content-Type': 'application/json; charset=utf-8', 'Access-Control-Allow-Origin': '*' },
          body: JSON.stringify({ error: String(e.message || e).slice(0, 300) })
        });
      }
    }

    // v2.4.6：匿名使用统计上报（POST /usage），透传设备头与 UA。
    if (req.method === 'POST' && (isUsage || isPrivateUsage)) {
      const chunks = [];
      req.on('data', (c) => chunks.push(c));
      req.on('end', async () => {
        try {
          const raw = Buffer.concat(chunks).toString('utf8');
          const resp = await main({
            path: '/usage',
            httpMethod: 'POST',
            body: raw,
            headers: {
              'X-Device-Id': deviceId,
              'X-Device-Alias': deviceAlias,
              'User-Agent': req.headers['user-agent'] || '',
            },
          });
          return send(res, resp);
        } catch (e) {
          return send(res, {
            statusCode: 500,
            headers: { 'Content-Type': 'application/json; charset=utf-8', 'Access-Control-Allow-Origin': '*' },
            body: JSON.stringify({ error: String(e.message || e).slice(0, 300) })
          });
        }
      });
      return;
    }

    send(res, {
      statusCode: 404,
      headers: { 'Content-Type': 'application/json; charset=utf-8', 'Access-Control-Allow-Origin': '*' },
      body: JSON.stringify({ error: 'Not Found' })
    });
  });
};

if (require.main === module) {
  exports.createProxyServer().listen(PORT, '0.0.0.0', () => {
    console.log('tingyou-update-proxy listening on ' + PORT);
  });
}
