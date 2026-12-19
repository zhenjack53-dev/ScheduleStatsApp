const cloud = require('wx-server-sdk');
const https = require('https');

cloud.init({ env: cloud.DYNAMIC_CURRENT_ENV });
const db = cloud.database();

const USERS_COL = 'om_users';
const CONFIG_COL = 'om_config';
const CONFIG_DOC_ID = 'tencent_docs_primary';
const AI_CONFIG_DOC_ID = 'ai_config_primary';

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
        timeout: 2500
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
      reject(new Error('请求腾讯文档超时'));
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

// 自动用 Refresh-Token 刷新 Access-Token 并回写云数据库（1 年免手动续期）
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
    await db.collection(CONFIG_COL).doc(CONFIG_DOC_ID).update({
      data: {
        accessToken: cfg.accessToken,
        refreshToken: cfg.refreshToken,
        tokenRefreshedAt: Date.now()
      }
    }).catch(() => {});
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

async function getPrimaryConfig() {
  try {
    const res = await db.collection(CONFIG_COL).doc(CONFIG_DOC_ID).get();
    return res.data || null;
  } catch (_) {
    return null;
  }
}

async function getAiConfig() {
  try {
    const res = await db.collection(CONFIG_COL).doc(AI_CONFIG_DOC_ID).get();
    return res.data || null;
  } catch (_) {
    return null;
  }
}

async function getUserRecord(openid) {
  const res = await db.collection(USERS_COL).where({ openid }).limit(1).get();
  return res.data && res.data[0] ? res.data[0] : null;
}

async function getRegisteredStaffDirectory() {
  const res = await db.collection(USERS_COL).limit(100).get();
  const list = res.data || [];
  const photographers = [];
  const makeupArtists = [];
  const customerServices = [];
  list.forEach((u) => {
    if (!['admin', 'editor', 'viewer'].includes(u.role)) return;
    const name = String(u.name || '').trim();
    if (!name) return;
    if (u.jobTitle === '摄影师' && !photographers.includes(name)) photographers.push(name);
    else if (u.jobTitle === '化妆师' && !makeupArtists.includes(name)) makeupArtists.push(name);
    else if (u.jobTitle === '客服' && !customerServices.includes(name)) customerServices.push(name);
  });
  return { photographers, makeupArtists, customerServices };
}

async function getTodayClaimStats() {
  const dayStart = getBeijingDayStartMs();
  const res = await db.collection(CONFIG_COL).where({ type: 'claim' }).orderBy('createdAt', 'desc').limit(100).get();
  const list = res.data || [];
  let pendingTotal = 0, todaySubmitted = 0, todayApproved = 0, todayRejected = 0;
  list.forEach((c) => {
    if (c.status === 'pending') pendingTotal += 1;
    if (c.createdAt >= dayStart) todaySubmitted += 1;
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

  await db.collection(CONFIG_COL).doc(claim._id).update({
    data: { status: 'approved', confirmedAt: Date.now(), writtenValue: newVal }
  });
  return newVal;
}

exports.main = async (event) => {
  try {
    const wxContext = cloud.getWXContext();
    const openid = wxContext.OPENID;
    const action = event.action;

    if (action === 'getProfile') {
      let user = await getUserRecord(openid);
      if (!user) {
        const countRes = await db.collection(USERS_COL).count();
        if ((countRes.total || 0) === 0) {
          const adminDoc = { openid, name: '主账号', jobTitle: '客服', role: 'admin', createdAt: Date.now(), updatedAt: Date.now() };
          const addRes = await db.collection(USERS_COL).add({ data: adminDoc });
          user = Object.assign({ _id: addRes._id }, adminDoc);
        } else {
          return { ok: true, user: { openid, name: '', jobTitle: '', role: 'guest' }, hasCloudConfig: !!(await getPrimaryConfig()) };
        }
      }
      const [cfg, aiCfg] = await Promise.all([getPrimaryConfig(), getAiConfig()]);
      let todayClaimStats = null;
      if (user.role === 'admin') {
        const stats = await getTodayClaimStats();
        todayClaimStats = {
          pendingTotal: stats.pendingTotal,
          todaySubmitted: stats.todaySubmitted,
          todayApproved: stats.todayApproved,
          todayRejected: stats.todayRejected
        };
      }
      const registeredStaff = await getRegisteredStaffDirectory();
      const hasAiConfig = !!(aiCfg && aiCfg.apiKey);
      const aiAvailableForMe = hasAiConfig && (user.role === 'admin' || !!aiCfg.allowStaff);
      return {
        ok: true,
        user: { _id: user._id, openid: user.openid, name: user.name, jobTitle: user.jobTitle || '', role: user.role },
        hasCloudConfig: !!(cfg && cfg.clientId && cfg.accessToken && cfg.openId),
        hasAiConfig,
        aiAvailableForMe,
        displayTitle: (cfg && cfg.displayTitle) || '腾讯文档档期表',
        todayClaimStats,
        registeredStaff
      };
    }

    if (action === 'requestAccess') {
      const name = String(event.name || '').trim();
      const jobTitle = String(event.jobTitle || '').trim();
      if (!name) return { ok: false, error: '请填写你的工作人员姓名' };
      if (!['化妆师', '摄影师', '客服'].includes(jobTitle)) return { ok: false, error: '请选择职位（化妆师 / 摄影师 / 客服）' };
      const existing = await getUserRecord(openid);
      if (existing) {
        await db.collection(USERS_COL).doc(existing._id).update({ data: { name, jobTitle, updatedAt: Date.now() } });
        return { ok: true, role: existing.role };
      }
      await db.collection(USERS_COL).add({
        data: { openid, name, jobTitle, role: 'pending', createdAt: Date.now(), updatedAt: Date.now() }
      });
      return { ok: true, role: 'pending' };
    }

    const user = await getUserRecord(openid);
    if (!user || !['admin', 'editor', 'viewer'].includes(user.role)) {
      return { ok: false, error: '暂无查看权限，请联系主账号审批开通' };
    }

    if (action === 'syncDocs') {
      const cfg = await getPrimaryConfig();
      if (!cfg || !cfg.clientId || !cfg.accessToken || !cfg.openId) {
        return { ok: false, error: '主账号尚未配置腾讯文档凭证，请联系主账号在「管理」页绑定' };
      }
      const fid = await resolveFileId(cfg);
      if (fid !== cfg.resolvedFileId) {
        db.collection(CONFIG_COL).doc(CONFIG_DOC_ID).update({ data: { resolvedFileId: fid } }).catch(() => {});
      }
      const sheets = await fetchSheets(fid, cfg);
      const rawSheets = await Promise.all(
        sheets.map(async (s) => {
          const { rows } = await fetchRange(fid, s.sheetId, 'A1:M150', cfg);
          return { name: s.title, rows };
        })
      );
      return { ok: true, fileName: cfg.displayTitle || '腾讯文档档期表', rawSheets };
    }

    if (action === 'submitClaim') {
      const { sheetName, rowNumber, customerName, appointmentDay, staffRole } = event;
      const rowNum = Number(rowNumber);
      if (!sheetName || !rowNum || rowNum < 2) return { ok: false, error: '订单信息无效' };
      if (!['photographer', 'makeupArtist'].includes(staffRole)) return { ok: false, error: '请选择认领角色' };
      const staffName = String(user.name || '').trim();
      if (!staffName) return { ok: false, error: '请联系管理员先为你设置工作人员姓名' };
      const dupRes = await db.collection(CONFIG_COL).where({
        type: 'claim', openid, sheetName, rowNumber: rowNum, staffRole, status: 'pending'
      }).limit(1).get();
      if (dupRes.data && dupRes.data.length > 0) return { ok: false, error: '已上报过该认领，请等待管理员确认' };
      await db.collection(CONFIG_COL).add({
        data: {
          type: 'claim', openid, staffName, staffRole, sheetName, rowNumber: rowNum,
          customerName: String(customerName || ''), appointmentDay: String(appointmentDay || ''),
          status: 'pending', createdAt: Date.now(), confirmedAt: 0
        }
      });
      return { ok: true };
    }

    if (action === 'myClaims') {
      const res = await db.collection(CONFIG_COL).where({ type: 'claim', openid }).orderBy('createdAt', 'desc').limit(50).get();
      return { ok: true, claims: res.data || [] };
    }

    if (action === 'appendBooking') {
      if (!['admin', 'editor'].includes(user.role)) return { ok: false, error: '仅查看权限无法写入' };
      const cfg = await getPrimaryConfig();
      if (!cfg || !cfg.clientId || !cfg.accessToken || !cfg.openId) return { ok: false, error: '主账号尚未配置腾讯文档凭证' };
      const draft = event.draft || {};
      const fid = await resolveFileId(cfg);
      const sheets = await fetchSheets(fid, cfg);
      const tname = String(draft.targetSheetName || '1月').trim();
      const target = sheets.find((s) => s.title === tname) || sheets.find((s) => s.title.includes(tname)) || sheets[0];
      if (!target) return { ok: false, error: `未找到工作表「${tname}」` };

      const { rows, sampleTextFormat } = await fetchRange(fid, target.sheetId, 'A1:M150', cfg);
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
      return { ok: true, sheetTitle: target.title, rowNumber: lastUsed + 2 };
    }

    if (action === 'updateBalanceStatus') {
      if (!['admin', 'editor'].includes(user.role)) return { ok: false, error: '仅查看权限无法修改尾款状态' };
      const cfg = await getPrimaryConfig();
      if (!cfg || !cfg.clientId || !cfg.accessToken || !cfg.openId) return { ok: false, error: '主账号尚未配置腾讯文档凭证' };
      const { sheetName, rowNumber, balanceStatus } = event;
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
      return { ok: true, sheetName, rowNumber: rowNum, balanceStatus: statusText };
    }

    if (action === 'getAiRuntimeConfig') {
      const aiCfg = await getAiConfig();
      if (!aiCfg || !aiCfg.apiKey) return { ok: false, error: '管理员尚未配置 AI 大模型' };
      if (user.role !== 'admin' && !aiCfg.allowStaff) {
        return { ok: false, error: '管理员暂未向员工开放 AI 助手' };
      }
      return {
        ok: true,
        aiConfig: {
          provider: aiCfg.provider || 'deepseek',
          baseUrl: aiCfg.baseUrl || 'https://api.deepseek.com/v1',
          apiKey: aiCfg.apiKey || '',
          model: aiCfg.model || 'deepseek-chat',
          allowStaff: !!aiCfg.allowStaff
        }
      };
    }

    // ========== 以下仅管理员可用 ==========
    if (user.role !== 'admin') return { ok: false, error: '仅管理员可执行此操作' };

    // 支持普通行更新 + 跨月改期（targetSheetName !== sheetName 时自动迁移到目标月份并清空原行）+ 退单清空
    if (action === 'updateBooking') {
      const cfg = await getPrimaryConfig();
      if (!cfg || !cfg.clientId || !cfg.accessToken || !cfg.openId) return { ok: false, error: '主账号尚未配置腾讯文档凭证' };
      const rec = event.record || {};
      const rowNum = Number(rec.rowNumber);
      if (!rec.sheetName || !rowNum || rowNum < 2) return { ok: false, error: '缺少工作表或行号' };

      const fid = await resolveFileId(cfg);
      const sheets = await fetchSheets(fid, cfg);
      const srcSheet = sheets.find((s) => s.title === rec.sheetName) || sheets.find((s) => s.title.includes(rec.sheetName));
      if (!srcSheet) return { ok: false, error: `未找到工作表「${rec.sheetName}」` };

      const url = `https://docs.qq.com/openapi/spreadsheet/v3/files/${encodeURIComponent(fid)}/batchUpdate`;

      // 情况 A：退单 / 取消（清空该行内容，保留表格整洁）
      if (event.cancelOrder) {
        const emptyVals = Array.from({ length: 13 }, () => ({ cellValue: { text: '' } }));
        await tdRequest(url, 'POST', cfg, {
          requests: [{
            updateRangeRequest: {
              sheetId: srcSheet.sheetId,
              gridData: { startRow: rowNum - 1, startColumn: 0, rows: [{ values: emptyVals }] }
            }
          }]
        });
        return { ok: true, cancelled: true };
      }

      const targetSheetName = String(rec.targetSheetName || rec.sheetName).trim();
      const isCrossMonth = targetSheetName !== rec.sheetName;

      if (isCrossMonth) {
        // 情况 B：跨月改期 -> 追加写入目标月份下一空行 + 清空原月份该行
        const dstSheet = sheets.find((s) => s.title === targetSheetName) || sheets.find((s) => s.title.includes(targetSheetName));
        if (!dstSheet) return { ok: false, error: `未找到目标月份工作表「${targetSheetName}」` };
        const { rows: dstRows, sampleTextFormat } = await fetchRange(fid, dstSheet.sheetId, 'A1:M150', cfg);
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
        const requests = [
          {
            updateRangeRequest: {
              sheetId: dstSheet.sheetId,
              gridData: { startRow: lastUsed + 1, startColumn: 0, rows: [{ values: buildRowPayloads(cells, cf) }] }
            }
          },
          {
            updateRangeRequest: {
              sheetId: srcSheet.sheetId,
              gridData: { startRow: rowNum - 1, startColumn: 0, rows: [{ values: emptyVals }] }
            }
          }
        ];
        await tdRequest(url, 'POST', cfg, { requests });
        return { ok: true, movedTo: dstSheet.title, rowNumber: lastUsed + 2 };
      }

      // 情况 C：同月原地更新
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
      return { ok: true, sheetName: srcSheet.title, rowNumber: rowNum };
    }

    if (action === 'adminListClaims') {
      const stats = await getTodayClaimStats();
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
      const { claimId, approve } = event;
      if (!claimId) return { ok: false, error: '缺少认领记录 ID' };
      const docRes = await db.collection(CONFIG_COL).doc(claimId).get();
      const claim = docRes.data;
      if (!claim || claim.type !== 'claim') return { ok: false, error: '认领记录不存在' };
      if (!approve) {
        await db.collection(CONFIG_COL).doc(claimId).update({ data: { status: 'rejected', confirmedAt: Date.now() } });
        return { ok: true, status: 'rejected' };
      }
      const cfg = await getPrimaryConfig();
      if (!cfg || !cfg.clientId || !cfg.accessToken || !cfg.openId) return { ok: false, error: '主账号尚未配置腾讯文档凭证' };
      const fid = await resolveFileId(cfg);
      const sheets = await fetchSheets(fid, cfg);
      const newVal = await approveSingleClaim(claim, cfg, fid, sheets);
      return { ok: true, status: 'approved', writtenValue: newVal };
    }

    // 批量一键确认所有待审批认领（最多一次处理 10 条防止 3s 超时）
    if (action === 'adminApproveAllPendingClaims') {
      const cfg = await getPrimaryConfig();
      if (!cfg || !cfg.clientId || !cfg.accessToken || !cfg.openId) return { ok: false, error: '主账号尚未配置腾讯文档凭证' };
      const res = await db.collection(CONFIG_COL).where({ type: 'claim', status: 'pending' }).limit(10).get();
      const pending = res.data || [];
      if (!pending.length) return { ok: true, approvedCount: 0 };
      const fid = await resolveFileId(cfg);
      const sheets = await fetchSheets(fid, cfg);
      let count = 0;
      for (const claim of pending) {
        await approveSingleClaim(claim, cfg, fid, sheets);
        count += 1;
      }
      return { ok: true, approvedCount: count };
    }

    if (action === 'adminGetConfig') {
      const cfg = await getPrimaryConfig();
      return {
        ok: true,
        config: cfg
          ? {
              displayTitle: cfg.displayTitle || '',
              documentInput: cfg.documentInput || '',
              clientId: cfg.clientId || '',
              clientSecret: cfg.clientSecret || '',
              openId: cfg.openId || '',
              accessToken: cfg.accessToken || '',
              refreshToken: cfg.refreshToken || ''
            }
          : { displayTitle: '2027档期', documentInput: '', clientId: '', clientSecret: '', openId: '', accessToken: '', refreshToken: '' }
      };
    }

    if (action === 'adminSaveConfig') {
      const c = event.config || {};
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
      await db.collection(CONFIG_COL).doc(CONFIG_DOC_ID).set({ data });
      return { ok: true, fileId: fid };
    }

    if (action === 'adminListUsers') {
      const res = await db.collection(USERS_COL).orderBy('createdAt', 'desc').limit(100).get();
      return { ok: true, users: res.data || [] };
    }

    if (action === 'adminUpdateUserRole') {
      const { userId, role, name, jobTitle } = event;
      const targetRes = await db.collection(USERS_COL).doc(userId).get().catch(() => null);
      const targetUser = targetRes && targetRes.data;
      if (!targetUser) return { ok: false, error: '用户不存在' };
      const patch = { updatedAt: Date.now() };
      if (role !== undefined) {
        if (!['admin', 'editor', 'viewer', 'pending', 'disabled'].includes(role)) return { ok: false, error: '无效权限' };
        if (role === 'disabled' && (targetUser.role === 'admin' || targetUser.openid === openid)) {
          return { ok: false, error: '管理员账号不可被禁用' };
        }
        if (targetUser.openid === openid && role !== 'admin') {
          return { ok: false, error: '不能取消当前登录账号的管理员权限' };
        }
        patch.role = role;
      }
      if (name !== undefined) {
        const trimmed = String(name).trim();
        if (!trimmed) return { ok: false, error: '姓名不能为空' };
        patch.name = trimmed;
      }
      if (jobTitle !== undefined) {
        if (!['化妆师', '摄影师', '客服'].includes(jobTitle)) return { ok: false, error: '职位无效' };
        patch.jobTitle = jobTitle;
      }
      await db.collection(USERS_COL).doc(userId).update({ data: patch });
      return { ok: true };
    }

    if (action === 'adminGetAiConfig') {
      const a = await getAiConfig();
      return {
        ok: true,
        aiConfig: a
          ? {
              provider: a.provider || 'deepseek',
              baseUrl: a.baseUrl || 'https://api.deepseek.com/v1',
              apiKey: a.apiKey || '',
              model: a.model || 'deepseek-chat',
              allowStaff: !!a.allowStaff
            }
          : { provider: 'deepseek', baseUrl: 'https://api.deepseek.com/v1', apiKey: '', model: 'deepseek-chat', allowStaff: false }
      };
    }

    if (action === 'adminSaveAiConfig') {
      const a = event.aiConfig || {};
      const data = {
        provider: String(a.provider || 'deepseek').trim(),
        baseUrl: String(a.baseUrl || '').trim(),
        apiKey: String(a.apiKey || '').trim(),
        model: String(a.model || '').trim(),
        allowStaff: !!a.allowStaff,
        updatedAt: Date.now()
      };
      await db.collection(CONFIG_COL).doc(AI_CONFIG_DOC_ID).set({ data });
      return { ok: true };
    }

    return { ok: false, error: `未知操作：${action}` };
  } catch (err) {
    return { ok: false, error: err.message || String(err) };
  }
};
