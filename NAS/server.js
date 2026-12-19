'use strict';

const http = require('http');
const https = require('https');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const zlib = require('zlib');

// 腾讯文档同步内存缓存（30 秒内多次打开秒回，写入或手动强刷时清空）
let docsCache = null;
const DOCS_CACHE_TTL_MS = 30 * 1000;
function invalidateDocsCache() { docsCache = null; }

const PORT = Number(process.env.PORT || 8788);
const DATA_DIR = process.env.DATA_DIR || path.join(__dirname, 'data');
const DB_FILE = path.join(DATA_DIR, 'db.json');
const PUBLIC_DIR = path.join(__dirname, 'public');

fs.mkdirSync(DATA_DIR, { recursive: true });

// ========== 本地 JSON 持久化存储（零依赖、原子写入） ==========
function defaultDb() {
  return {
    config: {
      displayTitle: '2027档期',
      documentInput: '',
      clientId: '',
      clientSecret: '',
      openId: '',
      accessToken: '',
      refreshToken: '',
      resolvedFileId: '',
      updatedAt: 0
    },
    aiConfig: {
      provider: 'deepseek',
      baseUrl: 'https://api.deepseek.com/v1',
      apiKey: '',
      model: 'deepseek-chat',
      updatedAt: 0
    },
    users: [],
    claims: [],
    sessions: {}
  };
}

let db = defaultDb();
function loadDb() {
  try {
    if (fs.existsSync(DB_FILE)) {
      const raw = JSON.parse(fs.readFileSync(DB_FILE, 'utf8'));
      db = Object.assign(defaultDb(), raw);
      if (!db.config) db.config = defaultDb().config;
      if (!db.aiConfig) db.aiConfig = defaultDb().aiConfig;
      if (!Array.isArray(db.users)) db.users = [];
      if (!Array.isArray(db.claims)) db.claims = [];
      if (!db.sessions || typeof db.sessions !== 'object') db.sessions = {};
    }
  } catch (err) {
    console.error('[OrangeMoon] Failed to load db.json, using defaults:', err.message);
    db = defaultDb();
  }
}

function saveDb() {
  const tmp = DB_FILE + '.tmp';
  fs.writeFileSync(tmp, JSON.stringify(db, null, 2), 'utf8');
  fs.renameSync(tmp, DB_FILE);
}

loadDb();

// ========== 密码哈希与会话 ==========
function hashPassword(password, salt) {
  const s = salt || crypto.randomBytes(16).toString('hex');
  const hash = crypto.scryptSync(String(password), s, 32).toString('hex');
  return `${s}:${hash}`;
}

function verifyPassword(password, stored) {
  if (!stored || !stored.includes(':')) return false;
  const [salt, expected] = stored.split(':');
  const actual = crypto.scryptSync(String(password), salt, 32).toString('hex');
  try {
    return crypto.timingSafeEqual(Buffer.from(actual, 'hex'), Buffer.from(expected, 'hex'));
  } catch (_) {
    return false;
  }
}

function createSession(userId, remember = true) {
  const token = crypto.randomBytes(32).toString('hex');
  const now = Date.now();
  // 清理超过 365 天的旧会话
  const expireBefore = now - 365 * 86400 * 1000;
  for (const [k, v] of Object.entries(db.sessions)) {
    if (!v || (v.lastActiveAt || v.createdAt || 0) < expireBefore) delete db.sessions[k];
  }
  db.sessions[token] = { userId, createdAt: now, lastActiveAt: now, remember: !!remember };
  saveDb();
  return token;
}

function getUserByToken(token) {
  if (!token) return null;
  const sess = db.sessions[token];
  if (!sess) return null;
  // 每隔 24 小时自动刷新活跃时间（滑动续期）
  const now = Date.now();
  if (!sess.lastActiveAt || now - sess.lastActiveAt > 86400 * 1000) {
    sess.lastActiveAt = now;
    saveDb();
  }
  return db.users.find((u) => u._id === sess.userId) || null;
}

function parseCookies(req) {
  const out = {};
  const raw = (req.headers && req.headers.cookie) || '';
  raw.split(';').forEach((part) => {
    const idx = part.indexOf('=');
    if (idx > 0) {
      const k = part.slice(0, idx).trim();
      const v = part.slice(idx + 1).trim();
      try { out[k] = decodeURIComponent(v); } catch (_) { out[k] = v; }
    }
  });
  return out;
}

function buildSessionCookie(token, remember) {
  if (!token) return 'om_token=; Path=/; Max-Age=0; SameSite=Lax';
  const maxAge = remember ? '; Max-Age=31536000' : '';
  return `om_token=${encodeURIComponent(token)}; Path=/${maxAge}; SameSite=Lax`;
}

function genId(prefix) {
  return `${prefix}_${Date.now().toString(36)}_${crypto.randomBytes(4).toString('hex')}`;
}

// ========== 通用大模型（OpenAI 兼容）调用器 ==========
function buildLlmEndpoint(baseUrl) {
  let u = String(baseUrl || '').trim().replace(/\/+$/, '');
  if (!u) throw new Error('尚未配置大模型 API 地址');
  if (!/\/chat\/completions$/i.test(u)) u += '/chat/completions';
  return u;
}

function callLLM(messages, opts = {}) {
  const cfg = Object.assign({}, db.aiConfig || {}, opts.overrideConfig || {});
  const apiKey = String(cfg.apiKey || '').trim();
  const model = String(cfg.model || '').trim();
  if (!apiKey) throw new Error('管理员尚未配置大模型 API Key，请先在「管理」页配置');
  if (!model) throw new Error('尚未填写模型名称');
  const endpoint = buildLlmEndpoint(cfg.baseUrl);
  const u = new URL(endpoint);
  const client = u.protocol === 'http:' ? http : https;

  const payload = JSON.stringify({
    model,
    messages,
    temperature: opts.temperature !== undefined ? opts.temperature : 0.2,
    max_tokens: opts.maxTokens || 1800
  });

  return new Promise((resolve, reject) => {
    const req = client.request(
      {
        hostname: u.hostname,
        port: u.port || (u.protocol === 'http:' ? 80 : 443),
        path: u.pathname + u.search,
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'Content-Length': Buffer.byteLength(payload),
          Authorization: `Bearer ${apiKey}`
        },
        timeout: 35000
      },
      (res) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8');
          let json = null;
          try { json = JSON.parse(text); } catch (_) {}
          if (res.statusCode < 200 || res.statusCode >= 300) {
            const errMsg = (json && json.error && (json.error.message || json.error)) || text.slice(0, 180);
            return reject(new Error(`大模型接口错误(${res.statusCode}): ${errMsg}`));
          }
          const content = json && json.choices && json.choices[0] && json.choices[0].message && json.choices[0].message.content;
          if (!content) return reject(new Error('大模型未返回有效内容'));
          resolve(String(content).trim());
        });
      }
    );
    req.on('error', (e) => reject(new Error(`连接大模型失败: ${e.message}`)));
    req.on('timeout', () => {
      req.destroy();
      reject(new Error('大模型响应超时（35s），请稍后重试'));
    });
    req.write(payload);
    req.end();
  });
}

function getBeijingNowText() {
  const d = new Date(Date.now() + 8 * 3600 * 1000);
  const days = ['日', '一', '二', '三', '四', '五', '六'];
  return `${d.getUTCFullYear()}年${d.getUTCMonth() + 1}月${d.getUTCDate()}日 星期${days[d.getUTCDay()]} ${String(d.getUTCHours()).padStart(2, '0')}:${String(d.getUTCMinutes()).padStart(2, '0')}`;
}

function extractJsonBlock(text) {
  const s = String(text || '').trim();
  const fenced = s.match(/```(?:json)?\s*([\s\S]*?)```/i);
  const candidate = fenced ? fenced[1].trim() : s;
  try { return JSON.parse(candidate); } catch (_) {}
  const arrMatch = candidate.match(/\[[\s\S]*\]/);
  if (arrMatch) { try { return JSON.parse(arrMatch[0]); } catch (_) {} }
  const objMatch = candidate.match(/\{[\s\S]*\}/);
  if (objMatch) { try { return JSON.parse(objMatch[0]); } catch (_) {} }
  throw new Error('AI 返回格式无法解析，请重试');
}

// ========== 腾讯文档 OpenAPI v3 封装（15 秒超时 + 自动续期） ==========
function httpsJsonRaw(urlStr, method, headers, bodyObj) {
  return new Promise((resolve, reject) => {
    const u = new URL(urlStr);
    const bodyStr = bodyObj ? JSON.stringify(bodyObj) : null;
    const reqHeaders = Object.assign({ Accept: 'application/json' }, headers || {});
    if (bodyStr) {
      reqHeaders['Content-Type'] = 'application/json';
      reqHeaders['Content-Length'] = Buffer.byteLength(bodyStr);
    }
    const req = https.request(
      {
        hostname: u.hostname,
        port: u.port || 443,
        path: u.pathname + u.search,
        method: method || 'GET',
        headers: reqHeaders,
        timeout: 15000
      },
      (res) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8');
          let json = null;
          try { json = JSON.parse(text); } catch (_) {}
          resolve({ statusCode: res.statusCode, text, json });
        });
      }
    );
    req.on('error', reject);
    req.on('timeout', () => {
      req.destroy();
      reject(new Error('请求腾讯文档超时（15s）'));
    });
    if (bodyStr) req.write(bodyStr);
    req.end();
  });
}

function tdHeaders(cfg) {
  return {
    'Access-Token': (cfg.accessToken || '').trim(),
    'Client-Id': (cfg.clientId || '').trim(),
    'Open-Id': (cfg.openId || '').trim()
  };
}

function isTokenExpiredResponse(resp) {
  if (resp.statusCode === 401) return true;
  if (!resp.json) return false;
  const ret = Number(resp.json.ret || resp.json.code || 0);
  return [37019, 10301, 400006].includes(ret);
}

async function refreshAccessTokenIfPossible(cfg) {
  const clientId = (cfg.clientId || '').trim();
  const clientSecret = (cfg.clientSecret || '').trim();
  const refreshToken = (cfg.refreshToken || '').trim();
  if (!clientId || !clientSecret || !refreshToken) return false;

  const url = `https://docs.qq.com/oauth/v2/token?client_id=${encodeURIComponent(clientId)}&client_secret=${encodeURIComponent(clientSecret)}&grant_type=refresh_token&refresh_token=${encodeURIComponent(refreshToken)}`;
  const resp = await httpsJsonRaw(url, 'GET', {}, null);
  if (resp.statusCode >= 200 && resp.statusCode < 300 && resp.json && resp.json.access_token) {
    cfg.accessToken = resp.json.access_token;
    if (resp.json.refresh_token) cfg.refreshToken = resp.json.refresh_token;
    cfg.tokenRefreshedAt = Date.now();
    db.config = Object.assign({}, db.config, {
      accessToken: cfg.accessToken,
      refreshToken: cfg.refreshToken,
      tokenRefreshedAt: cfg.tokenRefreshedAt
    });
    saveDb();
    return true;
  }
  return false;
}

async function tdRequest(urlStr, method, cfg, bodyObj) {
  let resp = await httpsJsonRaw(urlStr, method, tdHeaders(cfg), bodyObj);
  if (isTokenExpiredResponse(resp)) {
    const refreshed = await refreshAccessTokenIfPossible(cfg);
    if (refreshed) {
      resp = await httpsJsonRaw(urlStr, method, tdHeaders(cfg), bodyObj);
    }
  }
  if (resp.statusCode < 200 || resp.statusCode >= 300) {
    throw new Error(`HTTP ${resp.statusCode}: ${(resp.text || '').slice(0, 160)}`);
  }
  if (!resp.json) throw new Error('腾讯文档返回了非 JSON 内容');
  if (resp.json.ret && resp.json.ret !== 0) {
    throw new Error(`腾讯文档错误(${resp.json.ret}): ${resp.json.msg || ''}`);
  }
  if (resp.json.code && resp.json.code !== 0) {
    throw new Error(`腾讯文档错误(${resp.json.code}): ${resp.json.message || ''}`);
  }
  return resp.json;
}

async function resolveFileId(cfg) {
  const existing = (cfg.resolvedFileId || '').trim();
  if (existing.includes('$')) return existing;
  const inp = (cfg.documentInput || '').trim();
  if (!inp) throw new Error('主账号尚未配置腾讯文档链接');
  if (inp.includes('$') && !inp.includes('://')) return inp;
  const m = inp.match(/docs\.qq\.com\/(?:sheet|doc|smartsheet)\/([A-Za-z0-9_-]+)/);
  const encoded = m ? m[1] : inp.split('/').pop().split('?')[0];
  const url = `https://docs.qq.com/openapi/drive/v2/util/converter?type=2&value=${encodeURIComponent(encoded)}`;
  const json = await tdRequest(url, 'GET', cfg);
  const fid = json.data && (json.data.fileID || json.data.fileId);
  if (!fid) throw new Error('无法将腾讯文档链接转换为 fileID');
  return fid;
}

function extractCellText(cellObj) {
  const cv = (cellObj && cellObj.cellValue) || {};
  if (cv.text !== undefined && cv.text !== null) return String(cv.text);
  if (cv.time && typeof cv.time === 'object') {
    const t = cv.time;
    if (t.month && t.day) return `${t.month}月${t.day}日`;
    if (t.hour !== undefined || t.minute !== undefined) {
      return `${String(t.hour || 0).padStart(2, '0')}:${String(t.minute || 0).padStart(2, '0')}`;
    }
    return '';
  }
  if (cv.number !== undefined && cv.number !== null) {
    const n = Number(cv.number);
    return Math.abs(n - Math.round(n)) < 1e-4 ? String(Math.round(n)) : String(n);
  }
  if (cv.select && typeof cv.select === 'object') {
    const opts = {};
    (cv.select.options || []).forEach((o) => {
      if (o.id) opts[o.id] = o.text || '';
    });
    return (cv.select.value || []).map((id) => opts[id]).filter(Boolean).join('/');
  }
  if (cv.link && cv.link.text) return String(cv.link.text);
  if (cv.location && cv.location.name) return String(cv.location.name);
  return '';
}

async function fetchSheets(fid, cfg) {
  const url = `https://docs.qq.com/openapi/spreadsheet/v3/files/${encodeURIComponent(fid)}?concise=1`;
  const json = await tdRequest(url, 'GET', cfg);
  return (json.data || json).properties || [];
}

async function fetchRange(fid, sid, range, cfg) {
  const url = `https://docs.qq.com/openapi/spreadsheet/v3/files/${encodeURIComponent(fid)}/${encodeURIComponent(sid)}/${encodeURIComponent(range)}`;
  const json = await tdRequest(url, 'GET', cfg);
  const gd = (json.data || json).gridData || {};
  const rowsRaw = gd.rows || [];
  let sampleTextFormat = null;
  if (rowsRaw.length > 1) {
    for (const c of rowsRaw[1].values || []) {
      const tf = c.cellFormat && c.cellFormat.textFormat;
      if (tf && (tf.font || tf.fontSize)) {
        sampleTextFormat = tf;
        break;
      }
    }
  }
  const rows = rowsRaw.map((r) => (r.values || []).map(extractCellText));
  return { rows, sampleTextFormat };
}

function buildCellFormat(sampleTextFormat) {
  const tf = { font: 'Microsoft YaHei', fontSize: 11 };
  if (sampleTextFormat) {
    if (sampleTextFormat.font) tf.font = sampleTextFormat.font;
    if (sampleTextFormat.fontSize) tf.fontSize = sampleTextFormat.fontSize;
  }
  return { textFormat: tf };
}

function buildRowPayloads(cells, cf) {
  return cells.map((txt, idx) => {
    const s = String(txt === undefined || txt === null ? '' : txt).trim();
    if ([0, 6, 7, 8].includes(idx) && s !== '' && !isNaN(Number(s))) {
      return { cellValue: { number: Number(s) }, cellFormat: cf };
    }
    return { cellValue: { text: s }, cellFormat: cf };
  });
}

function getBeijingDayStartMs() {
  const now = Date.now();
  const offset = 8 * 3600 * 1000;
  return Math.floor((now + offset) / 86400000) * 86400000 - offset;
}

function getRegisteredStaffDirectory() {
  const photographers = [];
  const makeupArtists = [];
  const customerServices = [];
  db.users.forEach((u) => {
    if (!['admin', 'editor', 'viewer'].includes(u.role)) return;
    const name = String(u.name || '').trim();
    if (!name) return;
    if (u.jobTitle === '摄影师' && !photographers.includes(name)) photographers.push(name);
    else if (u.jobTitle === '化妆师' && !makeupArtists.includes(name)) makeupArtists.push(name);
    else if (u.jobTitle === '客服' && !customerServices.includes(name)) customerServices.push(name);
  });
  return { photographers, makeupArtists, customerServices };
}

function getTodayClaimStats() {
  const dayStart = getBeijingDayStartMs();
  const list = [...db.claims].sort((a, b) => (b.createdAt || 0) - (a.createdAt || 0));
  let pendingTotal = 0, todaySubmitted = 0, todayApproved = 0, todayRejected = 0;
  list.forEach((c) => {
    if (c.status === 'pending') pendingTotal += 1;
    if ((c.createdAt || 0) >= dayStart) todaySubmitted += 1;
    if (c.status === 'approved' && (c.confirmedAt || 0) >= dayStart) todayApproved += 1;
    if (c.status === 'rejected' && (c.confirmedAt || 0) >= dayStart) todayRejected += 1;
  });
  return { pendingTotal, todaySubmitted, todayApproved, todayRejected, claims: list };
}

async function approveSingleClaim(claim, cfg, fid, sheets) {
  const target = sheets.find((s) => s.title === claim.sheetName) || sheets.find((s) => s.title.includes(claim.sheetName));
  if (!target) throw new Error(`未找到工作表「${claim.sheetName}」`);

  const colIndex = claim.staffRole === 'photographer' ? 10 : 9;
  const colLetter = colIndex === 10 ? 'K' : 'J';
  const rowNum = Number(claim.rowNumber);

  const [{ rows: cellRows }, { sampleTextFormat }] = await Promise.all([
    fetchRange(fid, target.sheetId, `${colLetter}${rowNum}:${colLetter}${rowNum}`, cfg),
    fetchRange(fid, target.sheetId, 'A1:L2', cfg)
  ]);
  const currentVal = (cellRows[0] && cellRows[0][0] ? String(cellRows[0][0]).trim() : '');
  const existingNames = currentVal ? currentVal.split(/[/、+,，&｜|\s]+/).map((s) => s.trim()).filter(Boolean) : [];
  const newVal = existingNames.includes(claim.staffName)
    ? currentVal
    : (existingNames.length ? `${existingNames.join('/')}/${claim.staffName}` : claim.staffName);

  const cf = buildCellFormat(sampleTextFormat);
  const url = `https://docs.qq.com/openapi/spreadsheet/v3/files/${encodeURIComponent(fid)}/batchUpdate`;
  await tdRequest(url, 'POST', cfg, {
    requests: [
      {
        updateRangeRequest: {
          sheetId: target.sheetId,
          gridData: {
            startRow: rowNum - 1,
            startColumn: colIndex,
            rows: [{ values: [{ cellValue: { text: newVal }, cellFormat: cf }] }]
          }
        }
      }
    ]
  });

  claim.status = 'approved';
  claim.confirmedAt = Date.now();
  claim.writtenValue = newVal;
  saveDb();
  return newVal;
}

function publicUser(u) {
  return {
    _id: u._id,
    name: u.name,
    jobTitle: u.jobTitle || '',
    role: u.role,
    createdAt: u.createdAt || 0
  };
}

// ========== 业务 Action 分发 ==========
async function handleAction(user, body) {
  const action = body.action;

  if (action === 'getProfile') {
    const cfg = db.config || {};
    let todayClaimStats = null;
    if (user.role === 'admin') {
      const stats = getTodayClaimStats();
      todayClaimStats = {
        pendingTotal: stats.pendingTotal,
        todaySubmitted: stats.todaySubmitted,
        todayApproved: stats.todayApproved,
        todayRejected: stats.todayRejected
      };
    }
    return {
      ok: true,
      user: publicUser(user),
      hasCloudConfig: !!(cfg.clientId && cfg.accessToken && cfg.openId),
      hasAiConfig: !!(db.aiConfig && db.aiConfig.apiKey),
      displayTitle: cfg.displayTitle || '腾讯文档档期表',
      todayClaimStats,
      registeredStaff: getRegisteredStaffDirectory()
    };
  }

  if (!['admin', 'editor', 'viewer'].includes(user.role)) {
    return { ok: false, error: '暂无查看权限，请联系主账号审批开通' };
  }

  if (action === 'syncDocs') {
    const cfg = db.config || {};
    if (!cfg.clientId || !cfg.accessToken || !cfg.openId) {
      return { ok: false, error: '主账号尚未配置腾讯文档凭证，请在「管理」页绑定' };
    }
    const force = !!body.force;
    if (!force && docsCache && (Date.now() - docsCache.ts) < DOCS_CACHE_TTL_MS) {
      return Object.assign({ ok: true, cached: true }, docsCache.payload);
    }
    const fid = await resolveFileId(cfg);
    if (fid !== cfg.resolvedFileId) {
      db.config.resolvedFileId = fid;
      saveDb();
    }
    const sheets = await fetchSheets(fid, cfg);
    const rawSheets = await Promise.all(
      sheets.map(async (s) => {
        const { rows } = await fetchRange(fid, s.sheetId, 'A1:M200', cfg);
        return { name: s.title, rows };
      })
    );
    const payload = { fileName: cfg.displayTitle || '腾讯文档档期表', rawSheets };
    docsCache = { ts: Date.now(), payload };
    return Object.assign({ ok: true, cached: false }, payload);
  }

  if (action === 'submitClaim') {
    const { sheetName, rowNumber, customerName, appointmentDay, staffRole } = body;
    const rowNum = Number(rowNumber);
    if (!sheetName || !rowNum || rowNum < 2) return { ok: false, error: '订单信息无效' };
    if (!['photographer', 'makeupArtist'].includes(staffRole)) return { ok: false, error: '请选择认领角色' };
    const staffName = String(user.name || '').trim();
    if (!staffName) return { ok: false, error: '请联系管理员先为你设置工作人员姓名' };

    const dup = db.claims.find(
      (c) => c.userId === user._id && c.sheetName === sheetName && c.rowNumber === rowNum && c.staffRole === staffRole && c.status === 'pending'
    );
    if (dup) return { ok: false, error: '已上报过该认领，请等待管理员确认' };

    db.claims.push({
      _id: genId('clm'),
      userId: user._id,
      staffName,
      staffRole,
      sheetName,
      rowNumber: rowNum,
      customerName: String(customerName || ''),
      appointmentDay: String(appointmentDay || ''),
      status: 'pending',
      createdAt: Date.now(),
      confirmedAt: 0
    });
    saveDb();
    return { ok: true };
  }

  if (action === 'myClaims') {
    const claims = db.claims
      .filter((c) => c.userId === user._id)
      .sort((a, b) => (b.createdAt || 0) - (a.createdAt || 0))
      .slice(0, 80);
    return { ok: true, claims };
  }

  if (action === 'appendBooking') {
    if (!['admin', 'editor'].includes(user.role)) return { ok: false, error: '仅查看权限无法写入' };
    const cfg = db.config || {};
    if (!cfg.clientId || !cfg.accessToken || !cfg.openId) return { ok: false, error: '主账号尚未配置腾讯文档凭证' };
    const draft = body.draft || {};
    const fid = await resolveFileId(cfg);
    const sheets = await fetchSheets(fid, cfg);
    const tname = String(draft.targetSheetName || '1月').trim();
    const target = sheets.find((s) => s.title === tname) || sheets.find((s) => s.title.includes(tname)) || sheets[0];
    if (!target) return { ok: false, error: `未找到工作表「${tname}」` };

    const { rows, sampleTextFormat } = await fetchRange(fid, target.sheetId, 'A1:M200', cfg);
    let lastUsed = 0, dataCount = 0;
    rows.forEach((row, idx) => {
      if (idx >= 1 && row.slice(1).some((c) => String(c || '').trim() !== '')) { lastUsed = idx; dataCount += 1; }
    });

    const cf = buildCellFormat(sampleTextFormat);
    const cells = [
      String(dataCount + 1), draft.customerName || '', draft.contact || '', draft.appointmentDay || '',
      draft.appointmentTime || '', draft.preRemark || '', draft.deposit || '', draft.balance || '',
      draft.totalAmount || '', draft.makeupArtist || '', draft.photographer || '', draft.postRemark || '',
      draft.balanceStatus || '未结清'
    ];
    const requests = [];
    const headerRow = rows[0] || [];
    if (!String(headerRow[12] || '').trim()) {
      requests.push({
        updateRangeRequest: {
          sheetId: target.sheetId,
          gridData: { startRow: 0, startColumn: 12, rows: [{ values: [{ cellValue: { text: '尾款状态' }, cellFormat: { textFormat: { font: cf.textFormat.font, fontSize: cf.textFormat.fontSize, bold: true } } }] }] }
        }
      });
    }
    requests.push({
      updateRangeRequest: {
        sheetId: target.sheetId,
        gridData: { startRow: lastUsed + 1, startColumn: 0, rows: [{ values: buildRowPayloads(cells, cf) }] }
      }
    });
    const url = `https://docs.qq.com/openapi/spreadsheet/v3/files/${encodeURIComponent(fid)}/batchUpdate`;
    await tdRequest(url, 'POST', cfg, { requests });
    invalidateDocsCache();
    return { ok: true, sheetTitle: target.title, rowNumber: lastUsed + 2 };
  }

  if (action === 'updateBalanceStatus') {
    if (!['admin', 'editor'].includes(user.role)) return { ok: false, error: '仅查看权限无法修改尾款状态' };
    const cfg = db.config || {};
    if (!cfg.clientId || !cfg.accessToken || !cfg.openId) return { ok: false, error: '主账号尚未配置腾讯文档凭证' };
    const { sheetName, rowNumber, balanceStatus } = body;
    const rowNum = Number(rowNumber);
    if (!sheetName || !rowNum || rowNum < 2) return { ok: false, error: '无效行号' };
    const statusText = balanceStatus === '已结清' ? '已结清' : '未结清';

    const fid = await resolveFileId(cfg);
    const sheets = await fetchSheets(fid, cfg);
    const target = sheets.find((s) => s.title === sheetName) || sheets.find((s) => s.title.includes(sheetName));
    if (!target) return { ok: false, error: `未找到工作表「${sheetName}」` };

    const { rows, sampleTextFormat } = await fetchRange(fid, target.sheetId, 'A1:M2', cfg);
    const cf = buildCellFormat(sampleTextFormat);
    const requests = [];
    if (!String((rows[0] || [])[12] || '').trim()) {
      requests.push({
        updateRangeRequest: {
          sheetId: target.sheetId,
          gridData: { startRow: 0, startColumn: 12, rows: [{ values: [{ cellValue: { text: '尾款状态' }, cellFormat: { textFormat: { font: cf.textFormat.font, fontSize: cf.textFormat.fontSize, bold: true } } }] }] }
        }
      });
    }
    requests.push({
      updateRangeRequest: {
        sheetId: target.sheetId,
        gridData: { startRow: rowNum - 1, startColumn: 12, rows: [{ values: [{ cellValue: { text: statusText }, cellFormat: cf }] }] }
      }
    });
    const url = `https://docs.qq.com/openapi/spreadsheet/v3/files/${encodeURIComponent(fid)}/batchUpdate`;
    await tdRequest(url, 'POST', cfg, { requests });
    invalidateDocsCache();
    return { ok: true, sheetName, rowNumber: rowNum, balanceStatus: statusText };
  }

  if (action === 'aiParseBooking') {
    if (!['admin', 'editor'].includes(user.role)) return { ok: false, error: '仅管理员或编辑权限可使用 AI 快录' };
    const rawText = String(body.rawText || '').trim();
    if (!rawText) return { ok: false, error: '请先输入或粘贴预约聊天记录' };
    const knownPhotographers = Array.isArray(body.knownPhotographers) ? body.knownPhotographers : [];
    const knownMakeupArtists = Array.isArray(body.knownMakeupArtists) ? body.knownMakeupArtists : [];
    const nowText = getBeijingNowText();

    const sysPrompt = [
      '你是「橙月」摄影与化妆工作室的智能档期录入助手。',
      `当前北京时间：${nowText}。请根据当前时间准确换算“明天 / 后天 / 本周六 / 下周三”等相对日期。`,
      `已知摄影师名单：${knownPhotographers.length ? knownPhotographers.join('、') : '无'}。`,
      `已知化妆师名单：${knownMakeupArtists.length ? knownMakeupArtists.join('、') : '无'}。`,
      '请把用户输入的一段或多段预约聊天记录拆解为严格 JSON 数组（不要输出任何多余解释），每条订单包含字段：',
      'targetSheetName（例如 "5月"，必须为 "1月"~"12月" 之一）、customerName、contact、appointmentDay（例如 "5月12日"）、appointmentTime（24小时制如 "14:00"）、deposit（纯数字字符串或空）、balance（纯数字字符串或空）、totalAmount（纯数字字符串，若给了定金和尾款则自动求和）、photographer（多人用 / 分隔）、makeupArtist（多人用 / 分隔）、preRemark（风格/外景/特殊要求等）、balanceStatus（"已结清" 或 "未结清"，默认 "未结清"）。',
      '如果某字段未提及请填空字符串 ""。只返回 JSON 数组。'
    ].join('\n');

    const content = await callLLM([
      { role: 'system', content: sysPrompt },
      { role: 'user', content: rawText }
    ], { temperature: 0.1, maxTokens: 1600 });

    const parsed = extractJsonBlock(content);
    const list = Array.isArray(parsed) ? parsed : [parsed];
    const items = list.filter((x) => x && typeof x === 'object').map((x) => {
      const dep = x.deposit !== undefined && x.deposit !== null ? String(x.deposit).replace(/[^\d.]/g, '') : '';
      const bal = x.balance !== undefined && x.balance !== null ? String(x.balance).replace(/[^\d.]/g, '') : '';
      let tot = x.totalAmount !== undefined && x.totalAmount !== null ? String(x.totalAmount).replace(/[^\d.]/g, '') : '';
      if (!tot && (dep || bal)) {
        const s = (parseFloat(dep || '0') || 0) + (parseFloat(bal || '0') || 0);
        if (s > 0) tot = String(Math.round(s * 100) / 100);
      }
      return {
        targetSheetName: String(x.targetSheetName || '').trim() || '1月',
        customerName: String(x.customerName || '').trim(),
        contact: String(x.contact || '').trim(),
        appointmentDay: String(x.appointmentDay || '').trim(),
        appointmentTime: String(x.appointmentTime || '').trim(),
        deposit: dep,
        balance: bal,
        totalAmount: tot,
        photographer: String(x.photographer || '').trim(),
        makeupArtist: String(x.makeupArtist || '').trim(),
        preRemark: String(x.preRemark || '').trim(),
        postRemark: '',
        balanceStatus: x.balanceStatus === '已结清' ? '已结清' : '未结清'
      };
    });
    return { ok: true, items };
  }

  if (action === 'aiChat') {
    const question = String(body.question || '').trim();
    if (!question) return { ok: false, error: '请输入你想咨询的内容' };
    const history = Array.isArray(body.history) ? body.history.slice(-6) : [];
    const records = Array.isArray(body.records) ? body.records : [];
    const isAdmin = user.role === 'admin';
    const nowText = getBeijingNowText();

    // 严格按角色构建脱敏后的档期上下文：非管理员绝不传入任何金额字段
    const compactLines = records.slice(0, 260).map((r) => {
      const base = `${r.sheetName}|${r.appointmentDay || ''}|${r.appointmentTime || ''}|${r.customerName || ''}|摄:${r.photographer || '-'}|妆:${r.makeupArtist || '-'}${r.combinedRemarks ? `|注:${r.combinedRemarks}` : ''}`;
      if (!isAdmin) return base;
      return `${base}|定:${r.deposit || 0}|尾:${r.balance || 0}|总:${r.effectiveTotal || 0}|${r.balanceStatus || '未结清'}`;
    });

    const sysPrompt = [
      `你是「橙月」摄影与化妆工作室的专属 AI 档期助理。当前北京时间：${nowText}。`,
      `当前登录用户：${user.name}（职位：${user.jobTitle || '未设'}，权限：${isAdmin ? '管理员' : '员工'}）。`,
      isAdmin
        ? '用户是管理员，你可以统计营收、定金、尾款、未结清金额、员工业绩、排班空档，也可以帮写礼貌的微信提醒/催尾款话术。'
        : '重要安全规则：当前用户是非管理员员工，绝对不要估算或透露任何金额、定金、尾款、营业额数据；只回答排班安排、空档查询、客人备注与拍摄提醒话术。',
      '回答请简洁清晰、条理分明，如果用户让你写发给客人的微信话术，请直接给出可直接复制发送的温柔专业文案。',
      `以下是当前档期数据（共 ${records.length} 单，已展示前 ${compactLines.length} 单）：`,
      compactLines.length ? compactLines.join('\n') : '（暂无同步的档期数据）'
    ].join('\n');

    const msgs = [{ role: 'system', content: sysPrompt }];
    history.forEach((h) => {
      if (h && (h.role === 'user' || h.role === 'assistant') && h.content) {
        msgs.push({ role: h.role, content: String(h.content).slice(0, 1200) });
      }
    });
    msgs.push({ role: 'user', content: question });

    const reply = await callLLM(msgs, { temperature: 0.4, maxTokens: 1500 });
    return { ok: true, reply };
  }

  // ========== 以下仅管理员 ==========
  if (user.role !== 'admin') return { ok: false, error: '仅管理员可执行此操作' };

  if (action === 'updateBooking') {
    const cfg = db.config || {};
    if (!cfg.clientId || !cfg.accessToken || !cfg.openId) return { ok: false, error: '主账号尚未配置腾讯文档凭证' };
    const rec = body.record || {};
    const rowNum = Number(rec.rowNumber);
    if (!rec.sheetName || !rowNum || rowNum < 2) return { ok: false, error: '缺少工作表或行号' };

    const fid = await resolveFileId(cfg);
    const sheets = await fetchSheets(fid, cfg);
    const srcSheet = sheets.find((s) => s.title === rec.sheetName) || sheets.find((s) => s.title.includes(rec.sheetName));
    if (!srcSheet) return { ok: false, error: `未找到工作表「${rec.sheetName}」` };
    const url = `https://docs.qq.com/openapi/spreadsheet/v3/files/${encodeURIComponent(fid)}/batchUpdate`;

    if (body.cancelOrder) {
      const emptyVals = Array.from({ length: 13 }, () => ({ cellValue: { text: '' } }));
      await tdRequest(url, 'POST', cfg, {
        requests: [{
          updateRangeRequest: {
            sheetId: srcSheet.sheetId,
            gridData: { startRow: rowNum - 1, startColumn: 0, rows: [{ values: emptyVals }] }
          }
        }]
      });
      invalidateDocsCache();
      return { ok: true, cancelled: true };
    }

    const targetSheetName = String(rec.targetSheetName || rec.sheetName).trim();
    if (targetSheetName !== rec.sheetName) {
      const dstSheet = sheets.find((s) => s.title === targetSheetName) || sheets.find((s) => s.title.includes(targetSheetName));
      if (!dstSheet) return { ok: false, error: `未找到目标月份工作表「${targetSheetName}」` };
      const { rows: dstRows, sampleTextFormat } = await fetchRange(fid, dstSheet.sheetId, 'A1:M200', cfg);
      let lastUsed = 0, dataCount = 0;
      dstRows.forEach((row, idx) => {
        if (idx >= 1 && row.slice(1).some((c) => String(c || '').trim() !== '')) { lastUsed = idx; dataCount += 1; }
      });
      const cf = buildCellFormat(sampleTextFormat);
      const cells = [
        String(dataCount + 1), rec.customerName || '', rec.contact || '', rec.appointmentDay || '',
        rec.appointmentTime || '', rec.preRemark || '',
        rec.deposit !== undefined ? String(rec.deposit) : '',
        rec.balance !== undefined ? String(rec.balance) : '',
        rec.totalAmount !== undefined ? String(rec.totalAmount) : '',
        rec.makeupArtist || '', rec.photographer || '', rec.postRemark || '',
        rec.balanceStatus === '已结清' ? '已结清' : '未结清'
      ];
      const emptyVals = Array.from({ length: 13 }, () => ({ cellValue: { text: '' } }));
      await tdRequest(url, 'POST', cfg, {
        requests: [
          { updateRangeRequest: { sheetId: dstSheet.sheetId, gridData: { startRow: lastUsed + 1, startColumn: 0, rows: [{ values: buildRowPayloads(cells, cf) }] } } },
          { updateRangeRequest: { sheetId: srcSheet.sheetId, gridData: { startRow: rowNum - 1, startColumn: 0, rows: [{ values: emptyVals }] } } }
        ]
      });
      invalidateDocsCache();
      return { ok: true, movedTo: dstSheet.title, rowNumber: lastUsed + 2 };
    }

    const { rows, sampleTextFormat } = await fetchRange(fid, srcSheet.sheetId, 'A1:M2', cfg);
    const cf = buildCellFormat(sampleTextFormat);
    const cells = [
      rec.serialNo || '', rec.customerName || '', rec.contact || '', rec.appointmentDay || '',
      rec.appointmentTime || '', rec.preRemark || '',
      rec.deposit !== undefined ? String(rec.deposit) : '',
      rec.balance !== undefined ? String(rec.balance) : '',
      rec.totalAmount !== undefined ? String(rec.totalAmount) : '',
      rec.makeupArtist || '', rec.photographer || '', rec.postRemark || '',
      rec.balanceStatus === '已结清' ? '已结清' : '未结清'
    ];
    const requests = [];
    if (!String((rows[0] || [])[12] || '').trim()) {
      requests.push({
        updateRangeRequest: {
          sheetId: srcSheet.sheetId,
          gridData: { startRow: 0, startColumn: 12, rows: [{ values: [{ cellValue: { text: '尾款状态' }, cellFormat: { textFormat: { font: cf.textFormat.font, fontSize: cf.textFormat.fontSize, bold: true } } }] }] }
        }
      });
    }
    requests.push({
      updateRangeRequest: {
        sheetId: srcSheet.sheetId,
        gridData: { startRow: rowNum - 1, startColumn: 0, rows: [{ values: buildRowPayloads(cells, cf) }] }
      }
    });
    await tdRequest(url, 'POST', cfg, { requests });
    invalidateDocsCache();
    return { ok: true, sheetName: srcSheet.title, rowNumber: rowNum };
  }

  if (action === 'adminListClaims') {
    const stats = getTodayClaimStats();
    return {
      ok: true,
      todayStats: {
        pendingTotal: stats.pendingTotal,
        todaySubmitted: stats.todaySubmitted,
        todayApproved: stats.todayApproved,
        todayRejected: stats.todayRejected
      },
      claims: stats.claims
    };
  }

  if (action === 'adminReviewClaim') {
    const { claimId, approve } = body;
    const claim = db.claims.find((c) => c._id === claimId);
    if (!claim) return { ok: false, error: '认领记录不存在' };
    if (!approve) {
      claim.status = 'rejected';
      claim.confirmedAt = Date.now();
      saveDb();
      return { ok: true, status: 'rejected' };
    }
    const cfg = db.config || {};
    if (!cfg.clientId || !cfg.accessToken || !cfg.openId) return { ok: false, error: '主账号尚未配置腾讯文档凭证' };
    const fid = await resolveFileId(cfg);
    const sheets = await fetchSheets(fid, cfg);
    const newVal = await approveSingleClaim(claim, cfg, fid, sheets);
    invalidateDocsCache();
    return { ok: true, status: 'approved', writtenValue: newVal };
  }

  if (action === 'adminApproveAllPendingClaims') {
    const cfg = db.config || {};
    if (!cfg.clientId || !cfg.accessToken || !cfg.openId) return { ok: false, error: '主账号尚未配置腾讯文档凭证' };
    const pending = db.claims.filter((c) => c.status === 'pending');
    if (!pending.length) return { ok: true, approvedCount: 0 };
    const fid = await resolveFileId(cfg);
    const sheets = await fetchSheets(fid, cfg);
    let count = 0;
    for (const claim of pending) {
      await approveSingleClaim(claim, cfg, fid, sheets);
      count += 1;
    }
    invalidateDocsCache();
    return { ok: true, approvedCount: count };
  }

  if (action === 'adminGetConfig') {
    const c = db.config || {};
    return {
      ok: true,
      config: {
        displayTitle: c.displayTitle || '2027档期',
        documentInput: c.documentInput || '',
        clientId: c.clientId || '',
        clientSecret: c.clientSecret || '',
        openId: c.openId || '',
        accessToken: c.accessToken || '',
        refreshToken: c.refreshToken || ''
      }
    };
  }

  if (action === 'adminSaveConfig') {
    const c = body.config || {};
    const data = {
      displayTitle: String(c.displayTitle || '2027档期').trim(),
      documentInput: String(c.documentInput || '').trim(),
      clientId: String(c.clientId || '').trim(),
      clientSecret: String(c.clientSecret || '').trim(),
      openId: String(c.openId || '').trim(),
      accessToken: String(c.accessToken || '').trim(),
      refreshToken: String(c.refreshToken || '').trim(),
      resolvedFileId: '',
      updatedAt: Date.now()
    };
    const fid = await resolveFileId(data);
    data.resolvedFileId = fid;
    db.config = data;
    saveDb();
    invalidateDocsCache();
    return { ok: true, fileId: fid };
  }

  if (action === 'adminListUsers') {
    const users = [...db.users]
      .sort((a, b) => (b.createdAt || 0) - (a.createdAt || 0))
      .map(publicUser);
    return { ok: true, users };
  }

  if (action === 'adminUpdateUserRole') {
    const { userId, role, name, jobTitle, newPassword } = body;
    const target = db.users.find((u) => u._id === userId);
    if (!target) return { ok: false, error: '用户不存在' };
    if (role !== undefined) {
      if (!['admin', 'editor', 'viewer', 'pending', 'disabled'].includes(role)) return { ok: false, error: '无效权限' };
      if (role === 'disabled' && (target.role === 'admin' || target._id === user._id)) {
        return { ok: false, error: '管理员账号不可被禁用' };
      }
      if (target._id === user._id && role !== 'admin') {
        return { ok: false, error: '不能取消当前登录账号的管理员权限' };
      }
      target.role = role;
    }
    if (name !== undefined) {
      const trimmed = String(name).trim();
      if (!trimmed) return { ok: false, error: '姓名不能为空' };
      target.name = trimmed;
    }
    if (jobTitle !== undefined) {
      if (!['化妆师', '摄影师', '客服'].includes(jobTitle)) return { ok: false, error: '职位无效' };
      target.jobTitle = jobTitle;
    }
    if (newPassword !== undefined && String(newPassword).trim()) {
      const pwd = String(newPassword).trim();
      if (pwd.length < 4) return { ok: false, error: '新密码至少 4 位' };
      target.passwordHash = hashPassword(pwd);
    }
    target.updatedAt = Date.now();
    saveDb();
    return { ok: true };
  }

  if (action === 'adminGetAiConfig') {
    const a = db.aiConfig || defaultDb().aiConfig;
    return {
      ok: true,
      aiConfig: {
        provider: a.provider || 'deepseek',
        baseUrl: a.baseUrl || 'https://api.deepseek.com/v1',
        apiKey: a.apiKey || '',
        model: a.model || 'deepseek-chat'
      }
    };
  }

  if (action === 'adminSaveAiConfig') {
    const a = body.aiConfig || {};
    db.aiConfig = {
      provider: String(a.provider || 'deepseek').trim(),
      baseUrl: String(a.baseUrl || '').trim(),
      apiKey: String(a.apiKey || '').trim(),
      model: String(a.model || '').trim(),
      updatedAt: Date.now()
    };
    saveDb();
    return { ok: true };
  }

  if (action === 'adminTestAiConfig') {
    const a = body.aiConfig || db.aiConfig || {};
    const reply = await callLLM(
      [{ role: 'user', content: '请只回复“连接成功”四个字。' }],
      { overrideConfig: a, temperature: 0, maxTokens: 32 }
    );
    return { ok: true, reply };
  }

  return { ok: false, error: `未知操作：${action}` };
}

// ========== HTTP 服务器 ==========
const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon'
};

const GZIP_EXTS = new Set(['.html', '.js', '.css', '.json', '.svg']);

function sendJson(req, res, statusCode, obj, extraHeaders) {
  const raw = Buffer.from(JSON.stringify(obj), 'utf8');
  const headers = Object.assign({
    'Content-Type': 'application/json; charset=utf-8',
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'Content-Type, Authorization',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
    'Cache-Control': 'no-store'
  }, extraHeaders || {});
  const ae = String((req && req.headers && req.headers['accept-encoding']) || '');
  if (raw.length > 512 && ae.includes('gzip')) {
    const gz = zlib.gzipSync(raw, { level: 6 });
    headers['Content-Encoding'] = 'gzip';
    headers['Vary'] = 'Accept-Encoding';
    headers['Content-Length'] = gz.length;
    res.writeHead(statusCode, headers);
    return res.end(gz);
  }
  headers['Content-Length'] = raw.length;
  res.writeHead(statusCode, headers);
  res.end(raw);
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on('data', (c) => {
      size += c.length;
      if (size > 5 * 1024 * 1024) {
        req.destroy();
        reject(new Error('请求体过大'));
        return;
      }
      chunks.push(c);
    });
    req.on('end', () => {
      const text = Buffer.concat(chunks).toString('utf8').trim();
      if (!text) return resolve({});
      try { resolve(JSON.parse(text)); } catch (_) { reject(new Error('无效 JSON')); }
    });
    req.on('error', reject);
  });
}

function extractToken(req) {
  const auth = req.headers.authorization || '';
  if (auth.startsWith('Bearer ')) return auth.slice(7).trim();
  const cookies = parseCookies(req);
  return cookies.om_token || '';
}

const server = http.createServer(async (req, res) => {
  if (req.method === 'OPTIONS') {
    res.writeHead(204, {
      'Access-Control-Allow-Origin': '*',
      'Access-Control-Allow-Headers': 'Content-Type, Authorization',
      'Access-Control-Allow-Methods': 'GET, POST, OPTIONS'
    });
    return res.end();
  }

  const urlObj = new URL(req.url, `http://${req.headers.host || 'localhost'}`);
  const pathname = urlObj.pathname;

  try {
    if (pathname === '/api/health') {
      return sendJson(req, res, 200, { ok: true, time: Date.now(), version: '1.5.0-nas' });
    }

    if (pathname === '/api/status' && req.method === 'GET') {
      const token = extractToken(req);
      const user = getUserByToken(token);
      return sendJson(req, res, 200, {
        ok: true,
        initialized: db.users.length > 0,
        displayTitle: (db.config && db.config.displayTitle) || '橙月档期',
        loggedIn: !!user,
        token: user ? token : ''
      });
    }

    if (pathname === '/api/auth/setupAdmin' && req.method === 'POST') {
      if (db.users.length > 0) return sendJson(req, res, 400, { ok: false, error: '主账号已初始化，请直接登录' });
      const body = await readJsonBody(req);
      const name = String(body.name || '').trim();
      const password = String(body.password || '').trim();
      if (!name) return sendJson(req, res, 400, { ok: false, error: '请填写主账号姓名' });
      if (password.length < 4) return sendJson(req, res, 400, { ok: false, error: '密码至少 4 位' });
      const admin = {
        _id: genId('usr'),
        name,
        jobTitle: '客服',
        role: 'admin',
        passwordHash: hashPassword(password),
        createdAt: Date.now(),
        updatedAt: Date.now()
      };
      db.users.push(admin);
      saveDb();
      const token = createSession(admin._id, true);
      return sendJson(req, res, 200, { ok: true, token, user: publicUser(admin) }, {
        'Set-Cookie': buildSessionCookie(token, true)
      });
    }

    if (pathname === '/api/auth/register' && req.method === 'POST') {
      const body = await readJsonBody(req);
      const name = String(body.name || '').trim();
      const jobTitle = String(body.jobTitle || '').trim();
      const password = String(body.password || '').trim();
      if (!name) return sendJson(req, res, 400, { ok: false, error: '请填写你的工作人员姓名' });
      if (!['化妆师', '摄影师', '客服'].includes(jobTitle)) return sendJson(req, res, 400, { ok: false, error: '请选择职位（化妆师 / 摄影师 / 客服）' });
      if (password.length < 4) return sendJson(req, res, 400, { ok: false, error: '请设置至少 4 位登录密码' });
      const dup = db.users.find((u) => u.name === name);
      if (dup) return sendJson(req, res, 400, { ok: false, error: '该姓名已注册，请直接登录或联系管理员' });
      const u = {
        _id: genId('usr'),
        name,
        jobTitle,
        role: 'pending',
        passwordHash: hashPassword(password),
        createdAt: Date.now(),
        updatedAt: Date.now()
      };
      db.users.push(u);
      saveDb();
      const token = createSession(u._id, true);
      return sendJson(req, res, 200, { ok: true, token, user: publicUser(u) }, {
        'Set-Cookie': buildSessionCookie(token, true)
      });
    }

    if (pathname === '/api/auth/login' && req.method === 'POST') {
      const body = await readJsonBody(req);
      const name = String(body.name || '').trim();
      const password = String(body.password || '').trim();
      const remember = body.remember !== false;
      const u = db.users.find((item) => item.name === name);
      if (!u || !verifyPassword(password, u.passwordHash)) {
        return sendJson(req, res, 401, { ok: false, error: '姓名或密码错误' });
      }
      const token = createSession(u._id, remember);
      return sendJson(req, res, 200, { ok: true, token, user: publicUser(u) }, {
        'Set-Cookie': buildSessionCookie(token, remember)
      });
    }

    if (pathname === '/api/auth/logout' && req.method === 'POST') {
      const token = extractToken(req);
      if (token && db.sessions[token]) {
        delete db.sessions[token];
        saveDb();
      }
      return sendJson(req, res, 200, { ok: true }, {
        'Set-Cookie': buildSessionCookie('', false)
      });
    }

    if (pathname === '/api/action' && req.method === 'POST') {
      const token = extractToken(req);
      const user = getUserByToken(token);
      if (!user) return sendJson(req, res, 401, { ok: false, error: '登录已失效，请重新登录' });
      const body = await readJsonBody(req);
      const result = await handleAction(user, body);
      return sendJson(req, res, 200, result);
    }

    // 静态文件服务（带 ETag / Cache-Control / Gzip 压缩）
    let filePath = path.join(PUBLIC_DIR, pathname === '/' ? 'index.html' : decodeURIComponent(pathname));
    if (!filePath.startsWith(PUBLIC_DIR)) {
      res.writeHead(403);
      return res.end('Forbidden');
    }
    if (!fs.existsSync(filePath) || fs.statSync(filePath).isDirectory()) {
      filePath = path.join(PUBLIC_DIR, 'index.html');
    }
    const stat = fs.statSync(filePath);
    const ext = path.extname(filePath).toLowerCase();
    const etag = `W/"${stat.size}-${Math.floor(stat.mtimeMs)}"`;
    const cacheControl = ext === '.html'
      ? 'no-cache'
      : (ext === '.png' || ext === '.jpg' || ext === '.ico' ? 'public, max-age=604800' : 'public, max-age=86400');

    if (req.headers['if-none-match'] === etag) {
      res.writeHead(304, { ETag: etag, 'Cache-Control': cacheControl });
      return res.end();
    }

    const buf = fs.readFileSync(filePath);
    const headers = {
      'Content-Type': MIME[ext] || 'application/octet-stream',
      'Cache-Control': cacheControl,
      ETag: etag
    };
    const ae = String(req.headers['accept-encoding'] || '');
    if (GZIP_EXTS.has(ext) && buf.length > 512 && ae.includes('gzip')) {
      const gz = zlib.gzipSync(buf, { level: 6 });
      headers['Content-Encoding'] = 'gzip';
      headers['Vary'] = 'Accept-Encoding';
      headers['Content-Length'] = gz.length;
      res.writeHead(200, headers);
      return res.end(gz);
    }
    headers['Content-Length'] = buf.length;
    res.writeHead(200, headers);
    res.end(buf);
  } catch (err) {
    console.error('[OrangeMoon] Error:', err);
    sendJson(req, res, 500, { ok: false, error: err.message || String(err) });
  }
});

server.listen(PORT, '0.0.0.0', () => {
  console.log(`[OrangeMoon NAS] Server listening on http://0.0.0.0:${PORT}`);
  console.log(`[OrangeMoon NAS] Data directory: ${DATA_DIR}`);
});
