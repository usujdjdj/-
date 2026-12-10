// 越南购 Yuenangou — 静态站 + 订单接口（零依赖，gzip+缓存）
const http = require('http');
const https = require('https');
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');

// 手动加载同目录 .env（Altare 不支持自定义环境变量；.env 不进 git 仓库）
try {
  for (const line of fs.readFileSync(path.join(__dirname, '.env'), 'utf8').split('\n')) {
    const m = line.match(/^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/);
    if (m && !(m[1] in process.env)) process.env[m[1]] = m[2];
  }
} catch (e) {}

const PORT = process.env.PORT || process.env.SERVER_PORT || 25756;
const ROOT = path.join(__dirname, 'public');
const ORDERS_FILE = path.join(__dirname, 'orders.json');
const ADMIN_PASSWORD = process.env.ADMIN_PASSWORD || 'yuenangou888';
const TG_TOKEN = process.env.TELEGRAM_BOT_TOKEN || '';
const TG_CHAT = process.env.TELEGRAM_CHAT_ID || '';
const WX_SPT = process.env.WXPUSHER_SPT || '';
const RATE = 3930;

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg',
  '.webp': 'image/webp', '.svg': 'image/svg+xml', '.ico': 'image/x-icon',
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

function readOrders() {
  try { return JSON.parse(fs.readFileSync(ORDERS_FILE, 'utf8')); } catch (e) { return []; }
}
function saveOrders(list) {
  fs.writeFileSync(ORDERS_FILE, JSON.stringify(list, null, 1), 'utf8');
}
function fmtVnd(n) { return String(n).replace(/\B(?=(\d{3})+(?!\d))/g, '.') + '₫'; }

function sendTelegram(order, cb) {
  if (!TG_TOKEN || !TG_CHAT) return cb(false);
  const lines = order.items.map(i => `• ${i.name} ×${i.qty}  ${fmtVnd(i.price * i.qty)}`).join('\n');
  const text = `🛒 越南购待确认需求 ${order.orderNo}\n${lines}\n商品款合计：${fmtVnd(order.total)} ≈¥${(order.total / RATE).toFixed(1)}\n收货城市：${order.city}\n联系方式：${order.contact}${order.note ? '\n备注：' + order.note : ''}\n\n📋 图文清单：https://songngu.cv/o/${order.orderNo}?k=${order.viewKey}\n⚠️ 待确认：先联系买家核对商品价、跑腿费和收货城市，只收商品款、到账后再采买，不要自动采购。`;
  const body = JSON.stringify({ chat_id: TG_CHAT, text });
  const req = https.request({
    hostname: 'api.telegram.org',
    path: `/bot${TG_TOKEN}/sendMessage`,
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(body) },
  }, res => { res.resume(); cb(res.statusCode === 200); });
  req.on('error', () => cb(false));
  req.end(body);
}
const RETRY_DELAYS = [30e3, 120e3, 300e3, 900e3, 1800e3];
function markNotify(orderNo, status, tries) {
  const list = readOrders();
  const o = list.find(x => x.orderNo === orderNo);
  if (o) { o.notifyStatus = status; o.notifyTries = tries; saveOrders(list); }
}
function notifyTelegram(order) {
  const tries = (order.notifyTries || 0) + 1;
  sendTelegram(order, ok => {
    if (ok) return markNotify(order.orderNo, 'sent', tries);
    markNotify(order.orderNo, 'failed', tries);
    if (tries <= RETRY_DELAYS.length) {
      setTimeout(() => {
        const cur = readOrders().find(x => x.orderNo === order.orderNo);
        if (cur && cur.notifyStatus !== 'sent') notifyTelegram(cur);
      }, RETRY_DELAYS[tries - 1]).unref();
    }
  });
}
// 启动时重试未送达的通知，不丢单
setTimeout(() => {
  readOrders().filter(o => o.notifyStatus && o.notifyStatus !== 'sent' && (o.notifyTries || 0) <= RETRY_DELAYS.length)
    .forEach(o => notifyTelegram(o));
}, 5000).unref();

function notifyWxPusher(order) {
  if (!WX_SPT) return;
  const lines = order.items.map(i => `${i.name} ×${i.qty}  ${fmtVnd(i.price * i.qty)}`).join('\n');
  const text = `越南购新订单 ${order.orderNo}\n${lines}\n商品款合计：${fmtVnd(order.total)} ≈¥${(order.total / RATE).toFixed(1)}\n收货城市：${order.city}\n联系方式：${order.contact}${order.note ? '\n备注：' + order.note : ''}`;
  const url = 'https://wxpusher.zjiecode.com/api/send/message/' + WX_SPT + '/' + encodeURIComponent(text);
  https.get(url, res => { res.resume(); }).on('error', () => {});
}

const ADMIN_HTML = `<!DOCTYPE html><html lang="zh-CN"><head><meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0"><title>越南购订单后台</title>
<style>body{font-family:-apple-system,"PingFang SC","Microsoft YaHei",sans-serif;background:#f6efe4;margin:0;padding:18px;color:#222}
h1{font-size:20px;color:#3b2416}.order{background:#fff;border-radius:14px;padding:16px;margin:12px 0;box-shadow:0 3px 12px rgba(59,36,22,.08)}
.order b{color:#ff5000}.meta{color:#777;font-size:13px;margin-top:6px;line-height:1.7}
input{padding:12px;border:1px solid #ddd;border-radius:10px;font-size:15px;width:220px}
button{padding:12px 22px;border:0;border-radius:999px;background:#ff5000;color:#fff;font-weight:700;font-size:15px;cursor:pointer}</style></head>
<body><h1>越南购 · 订单后台</h1><div id="app"></div>
<script>
let pw = sessionStorage.getItem('yg_pw') || '';
async function load(){
  if(!pw){ document.getElementById('app').innerHTML =
    '<p>输入后台密码查看订单：</p><input id="pw" type="password" placeholder="后台密码"> <button onclick="login()">查看</button>';
    return; }
  const r = await fetch('/api/orders?pw=' + encodeURIComponent(pw));
  if(r.status === 401){ pw=''; sessionStorage.removeItem('yg_pw'); alert('密码不对'); return load(); }
  const d = await r.json();
  const fmt = n => String(n).replace(/\\B(?=(\\d{3})+(?!\\d))/g, '.') + '₫';
  document.getElementById('app').innerHTML = d.orders.length ? d.orders.slice().reverse().map(o =>
    '<div class="order"><div>订单号 <b>' + o.orderNo + '</b> · ' + new Date(o.time).toLocaleString('zh-CN') + '</div>' +
    o.items.map(i => '<div>' + i.name + ' ×' + i.qty + '　' + fmt(i.price * i.qty) + '</div>').join('') +
    '<div>商品款合计 <b>' + fmt(o.total) + '</b> ≈¥' + (o.total / 3930).toFixed(1) + '</div>' +
    '<div class="meta">收货城市：' + o.city + '<br>联系方式：' + o.contact + (o.note ? '<br>备注：' + o.note : '') + '</div></div>'
  ).join('') : '<p>还没有订单</p>';
}
function login(){ pw = document.getElementById('pw').value; sessionStorage.setItem('yg_pw', pw); load(); }
load();
</script></body></html>`;

const orderHits = new Map(); // ip -> [timestamps]
function rateLimited(ip) {
  const now = Date.now();
  const list = (orderHits.get(ip) || []).filter(t => now - t < 10 * 60 * 1000);
  if (list.length >= 3) { orderHits.set(ip, list); return true; }
  list.push(now);
  orderHits.set(ip, list);
  return false;
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://x');
  const urlPath = decodeURIComponent(url.pathname);

  if (urlPath === '/api/orders' && req.method === 'POST') {
    let body = '';
    req.on('data', c => { body += c; if (body.length > 200000) req.destroy(); });
    req.on('end', () => {
      try {
        const d = JSON.parse(body);
        if (d.website) throw new Error('提交失败'); // 蜜罐：真人不会填
        const ip = String(req.headers['x-forwarded-for'] || req.socket.remoteAddress || '').split(',')[0].trim();
        if (rateLimited(ip)) {
          res.writeHead(429, { 'Content-Type': 'application/json' });
          return res.end(JSON.stringify({ ok: false, error: '提交太频繁，请10分钟后再试，或直接加微信下单' }));
        }
        const items = Array.isArray(d.items) ? d.items.slice(0, 100) : [];
        const city = String(d.city || '').slice(0, 50).trim();
        const contact = String(d.contact || '').slice(0, 50).trim();
        if (!items.length || !city || !contact) throw new Error('信息不完整');
        if (!/^[A-Za-z0-9_\-]{5,30}$/.test(contact) && !/^\+?\d[\d\s\-]{6,17}$/.test(contact)) throw new Error('联系方式格式不对，请填微信号或手机号');
        const clean = items.map(i => ({
          name: String(i.name || '').slice(0, 120),
          price: Math.max(0, Math.floor(Number(i.price) || 0)),
          qty: Math.min(999, Math.max(1, Math.floor(Number(i.qty) || 1))),
          img: /^https?:\/\//.test(String(i.img || '')) ? String(i.img).slice(0, 500) : '',
        })).filter(i => i.name);
        if (!clean.length) throw new Error('信息不完整');
        const total = clean.reduce((a, i) => a + i.price * i.qty, 0);
        const order = {
          orderNo: 'YG' + Date.now().toString(36).toUpperCase(),
          viewKey: Math.random().toString(36).slice(2, 10),
          time: Date.now(), items: clean, total, city, contact,
          note: String(d.note || '').slice(0, 200), status: '待确认', notifyStatus: 'pending', notifyTries: 0,
        };
        const list = readOrders();
        const idem = String(d.idem || '').slice(0, 64);
        if (idem) {
          const dup = list.find(o => o.idem === idem);
          if (dup) {
            res.writeHead(200, { 'Content-Type': 'application/json' });
            return res.end(JSON.stringify({ ok: true, orderNo: dup.orderNo, duplicate: true }));
          }
          order.idem = idem;
        }
        list.push(order);
        saveOrders(list);
        notifyTelegram(order);
        notifyWxPusher(order);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok: true, orderNo: order.orderNo }));
      } catch (e) {
        res.writeHead(400, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok: false, error: e.message }));
      }
    });
    return;
  }

  if (urlPath === '/api/orders' && req.method === 'GET') {
    if (url.searchParams.get('pw') !== ADMIN_PASSWORD) {
      res.writeHead(401, { 'Content-Type': 'application/json' });
      return res.end(JSON.stringify({ ok: false }));
    }
    res.writeHead(200, { 'Content-Type': 'application/json' });
    return res.end(JSON.stringify({ ok: true, orders: readOrders() }));
  }

  if (urlPath === '/api/health') {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    return res.end(JSON.stringify({ ok: true, wxPush: !!WX_SPT, dir: __dirname }));
  }

  if (urlPath.startsWith('/o/')) {
    const orderNo = urlPath.slice(3);
    const order = readOrders().find(o => o.orderNo === orderNo);
    if (!order || url.searchParams.get('k') !== order.viewKey) {
      res.writeHead(404, { 'Content-Type': 'text/html; charset=utf-8' });
      return res.end('<meta charset="UTF-8"><p style="font-family:sans-serif;padding:30px">订单不存在或链接无效</p>');
    }
    const esc = t => String(t).replace(/&/g, '&amp;').replace(/</g, '&lt;');
    const rows = order.items.map(i => `
      <div class="row">
        ${i.img ? `<img src="${esc(i.img)}" referrerpolicy="no-referrer">` : '<div class="noimg"></div>'}
        <div class="info"><div class="nm">${esc(i.name)}</div>
        <div class="sub">单价 ${fmtVnd(i.price)} ≈¥${(i.price / RATE).toFixed(1)}</div></div>
        <div class="right"><div class="amt">${fmtVnd(i.price * i.qty)}</div><div class="qty">${i.qty}</div></div>
      </div>`).join('');
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    return res.end(`<!DOCTYPE html><html lang="zh-CN"><head><meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0"><title>订单 ${order.orderNo}</title>
<style>body{font-family:-apple-system,"PingFang SC","Microsoft YaHei",sans-serif;background:#f6efe4;margin:0;padding:18px;color:#222}
.card{background:#fff;border-radius:18px;padding:20px;max-width:640px;margin:0 auto;box-shadow:0 4px 18px rgba(59,36,22,.08)}
h1{font-size:19px;color:#3b2416;margin:0 0 4px}.meta{color:#8a7a6a;font-size:13.5px;line-height:1.8;margin-bottom:8px}
.row{display:flex;gap:14px;align-items:center;padding:14px 0;border-bottom:1px solid #f0e6d6}
.row img,.noimg{width:72px;height:72px;object-fit:contain;border-radius:14px;background:#fff;border:1px solid #f0e6d6;flex:none}
.info{flex:1;min-width:0}.nm{font-size:15.5px;line-height:1.45}.sub{color:#8a7a6a;font-size:13px;margin-top:4px}
.right{text-align:right;flex:none}.amt{font-weight:700;font-size:16px}
.qty{display:inline-flex;align-items:center;justify-content:center;width:34px;height:34px;border:2px solid #1a9e54;border-radius:50%;font-weight:700;margin-top:8px}
.total{margin-top:16px;font-size:16px}.total b{color:#ff5000;font-size:20px}
.note{color:#8a7a6a;font-size:13px;margin-top:6px;line-height:1.7}</style></head>
<body><div class="card"><h1>越南购订单 ${order.orderNo}</h1>
<div class="meta">${new Date(order.time).toLocaleString('zh-CN')}<br>收货城市：${esc(order.city)} · 联系方式：${esc(order.contact)}${order.note ? '<br>备注：' + esc(order.note) : ''}</div>
${rows}
<div class="total">商品款合计：<b>${fmtVnd(order.total)}</b> ≈ ¥${(order.total / RATE).toFixed(1)}</div>
<div class="note">不含跑腿费和快递费。先付商品款采买，发件后按快递实际出单金额与跑腿费一起结清。</div>
</div></body></html>`);
  }

  if (urlPath === '/admin') {
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    return res.end(ADMIN_HTML);
  }

  let filePath = path.join(ROOT, urlPath === '/' ? '/index.html' : urlPath);
  if (!filePath.startsWith(ROOT)) { res.writeHead(403); return res.end('Forbidden'); }
  let entry;
  try { entry = load(filePath); }
  catch (e) {
    try { entry = load(path.join(ROOT, 'index.html')); filePath = path.join(ROOT, 'index.html'); }
    catch (e2) { res.writeHead(404); return res.end('Not Found'); }
  }
  const type = MIME[path.extname(filePath)] || 'application/octet-stream';
  const useGz = /\bgzip\b/.test(req.headers['accept-encoding'] || '');
  res.writeHead(200, {
    'Content-Type': type,
    'Cache-Control': type.startsWith('text/html') ? 'no-cache' : 'public, max-age=86400',
    ...(useGz ? { 'Content-Encoding': 'gzip' } : {}),
  });
  res.end(useGz ? entry.gz : entry.data);
});

server.listen(PORT, '0.0.0.0', () => {
  console.log(`Yuenangou running on port ${PORT}`);
});
