// 越南购 Yuenangou — 零依赖静态站服务器（带 gzip 压缩和缓存）
const http = require('http');
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');

const PORT = process.env.PORT || process.env.SERVER_PORT || 25756;
const ROOT = path.join(__dirname, 'public');

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
};

const cache = new Map();
function load(filePath) {
  const stat = fs.statSync(filePath);
  const hit = cache.get(filePath);
  if (hit && hit.mtime === stat.mtimeMs) return hit;
  const data = fs.readFileSync(filePath);
  const entry = { mtime: stat.mtimeMs, data, gz: zlib.gzipSync(data, { level: 6 }) };
  cache.set(filePath, entry);
  return entry;
}

const server = http.createServer((req, res) => {
  let urlPath = decodeURIComponent(req.url.split('?')[0]);
  if (urlPath === '/') urlPath = '/index.html';
  const filePath = path.join(ROOT, urlPath);
  if (!filePath.startsWith(ROOT)) {
    res.writeHead(403); return res.end('Forbidden');
  }
  let entry;
  try {
    entry = load(filePath);
  } catch (e) {
    try { entry = load(path.join(ROOT, 'index.html')); }
    catch (e2) { res.writeHead(404); return res.end('Not Found'); }
    urlPath = '/index.html';
  }
  const type = MIME[path.extname(urlPath)] || 'application/octet-stream';
  const useGz = /\bgzip\b/.test(req.headers['accept-encoding'] || '');
  res.writeHead(200, {
    'Content-Type': type,
    'Cache-Control': 'public, max-age=86400',
    ...(useGz ? { 'Content-Encoding': 'gzip' } : {}),
  });
  res.end(useGz ? entry.gz : entry.data);
});

server.listen(PORT, '0.0.0.0', () => {
  console.log(`Yuenangou running on port ${PORT}`);
});
