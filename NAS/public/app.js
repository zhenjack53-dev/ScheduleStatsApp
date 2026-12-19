'use strict';

(function () {
  const A = window.OMAnalyzer;
  const SP = window.OMSmartParser;

  const MONTHS = Array.from({ length: 12 }, (_, i) => `${i + 1}月`);
  const JOB_TITLES = ['化妆师', '摄影师', '客服'];
  const ROLE_LABELS = { admin: '管理员', editor: '查看+编辑', viewer: '仅查看', pending: '待审批', disabled: '已禁用' };

  const today = new Date();
  const TODAY_MONTH = today.getMonth() + 1;
  const TODAY_DAY = today.getDate();

  function getSavedToken() {
    return localStorage.getItem('om_token') || sessionStorage.getItem('om_token') || '';
  }
  function saveAuthToken(token, remember, name) {
    state.token = token || '';
    if (name) {
      state.lastName = name;
      try { localStorage.setItem('om_last_name', name); } catch (_) {}
    }
    try { localStorage.setItem('om_remember', remember ? '1' : '0'); } catch (_) {}
    try {
      if (remember) {
        localStorage.setItem('om_token', state.token);
        sessionStorage.removeItem('om_token');
      } else {
        sessionStorage.setItem('om_token', state.token);
        localStorage.removeItem('om_token');
      }
    } catch (_) {}
  }
  function clearAuthToken() {
    state.token = '';
    state.user = null;
    try { localStorage.removeItem('om_token'); } catch (_) {}
    try { sessionStorage.removeItem('om_token'); } catch (_) {}
  }

  const state = {
    booting: true,
    initialized: true,
    token: getSavedToken(),
    rememberMe: localStorage.getItem('om_remember') !== '0',
    lastName: localStorage.getItem('om_last_name') || '',
    theme: localStorage.getItem('om_theme') || 'system',
    authMode: 'login', // login | register | setup
    user: null,
    hasCloudConfig: false,
    hasAiConfig: false,
    displayTitle: '橙月档期',
    todayClaimStats: null,
    registeredStaff: { photographers: [], makeupArtists: [], customerServices: [] },

    workbook: null,
    syncing: false,
    activeTab: 'filter',
    expandedIds: {},

    // 筛选页默认显示今天
    filter: {
      sheetName: `${TODAY_MONTH}月`,
      day: TODAY_DAY, // null 表示不限日期
      showCalendar: false,
      calYear: today.getFullYear(),
      calMonth: TODAY_MONTH,
      customerQuery: '',
      staffRole: 'all', // all | photographer | makeupArtist
      staffName: '',
      balanceFilter: 'all', // all | unpaid | paid
      onlyAnomaly: false
    },

    // 快录表单
    quick: {
      rawText: '',
      targetSheetName: `${TODAY_MONTH}月`,
      customerName: '',
      contact: '',
      appointmentDay: `${TODAY_MONTH}月${TODAY_DAY}日`,
      appointmentTime: '',
      deposit: '',
      balance: '',
      totalAmount: '',
      makeupArtist: '',
      photographer: '',
      preRemark: '',
      postRemark: '',
      balanceStatus: '未结清'
    },

    // 人员页
    staffTabRole: 'photographer',

    // 管理页
    adminConfig: {
      displayTitle: '2027档期',
      documentInput: '',
      clientId: '',
      clientSecret: '',
      openId: '',
      accessToken: '',
      refreshToken: ''
    },
    aiConfig: {
      provider: 'deepseek',
      baseUrl: 'https://api.deepseek.com/v1',
      apiKey: '',
      model: 'deepseek-chat'
    },
    aiParsing: false,
    aiBatchItems: [],
    aiModalOpen: false,
    aiSending: false,
    aiMessages: [],
    adminUsers: [],
    adminClaims: [],
    myClaims: [],

    // 编辑弹窗
    editingRecord: null,
    editingUser: null
  };

  function applyTheme(theme) {
    state.theme = theme;
    localStorage.setItem('om_theme', theme);
    document.documentElement.setAttribute('data-theme', theme);
  }
  applyTheme(state.theme);

  let toastTimer = null;
  function showToast(msg) {
    const el = document.getElementById('toast');
    el.textContent = msg;
    el.style.display = 'block';
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { el.style.display = 'none'; }, 2400);
  }

  async function api(url, body, method = 'POST') {
    const headers = { 'Content-Type': 'application/json' };
    if (state.token) headers.Authorization = `Bearer ${state.token}`;
    const res = await fetch(url, {
      method,
      headers,
      credentials: 'same-origin',
      body: method === 'GET' ? undefined : JSON.stringify(body || {})
    });
    const data = await res.json().catch(() => ({ ok: false, error: '服务器返回异常' }));
    if (res.status === 401 && url === '/api/action') {
      clearAuthToken();
      render();
      throw new Error(data.error || '登录已失效');
    }
    return data;
  }

  async function callAction(action, payload) {
    const res = await api('/api/action', Object.assign({ action }, payload || {}));
    if (!res.ok) throw new Error(res.error || '操作失败');
    return res;
  }

  function esc(s) {
    return String(s === undefined || s === null ? '' : s)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function parseDayNum(dayStr) {
    const m = String(dayStr || '').match(/(\d{1,2})\s*(?:日|号)?$/);
    if (!m) {
      const m2 = String(dayStr || '').match(/(\d{1,2})[月\/\-](\d{1,2})/);
      return m2 ? Number(m2[2]) : null;
    }
    return Number(m[1]);
  }

  function timeToMinutes(t) {
    const m = String(t || '').match(/(\d{1,2}):(\d{1,2})/);
    if (!m) return 9999;
    return Number(m[1]) * 60 + Number(m[2]);
  }

  function getKnownStaff(role) {
    const set = new Set();
    const reg = role === 'photographer' ? state.registeredStaff.photographers : state.registeredStaff.makeupArtists;
    (reg || []).forEach((n) => set.add(n));
    if (state.workbook) {
      A.allStaffNames(state.workbook, role).forEach((n) => set.add(n));
    }
    return Array.from(set).sort();
  }

  function getAllFilterStaff() {
    const set = new Set();
    getKnownStaff('photographer').forEach((n) => set.add(n));
    getKnownStaff('makeupArtist').forEach((n) => set.add(n));
    (state.registeredStaff.customerServices || []).forEach((n) => set.add(n));
    return Array.from(set).sort();
  }

  function findTimeConflicts(sheetName, dayStr, timeStr, photographer, makeupArtist, excludeId) {
    if (!state.workbook) return [];
    const targetDay = parseDayNum(dayStr);
    const targetMin = timeToMinutes(timeStr);
    if (!targetDay || targetMin >= 9999) return [];
    const pgs = A.splitStaffNames(photographer);
    const mks = A.splitStaffNames(makeupArtist);
    if (!pgs.length && !mks.length) return [];

    const conflicts = [];
    for (const r of state.workbook.records || []) {
      if (excludeId && r.id === excludeId) continue;
      if (r.sheetName !== sheetName) continue;
      if (parseDayNum(r.appointmentDay) !== targetDay) continue;
      const rMin = timeToMinutes(r.appointmentTime);
      if (rMin >= 9999 || Math.abs(rMin - targetMin) > 120) continue;
      const rPgs = A.splitStaffNames(r.photographer);
      const rMks = A.splitStaffNames(r.makeupArtist);
      const hitPg = pgs.filter((n) => rPgs.includes(n));
      const hitMk = mks.filter((n) => rMks.includes(n));
      if (hitPg.length || hitMk.length) {
        conflicts.push(`${r.appointmentTime} ${r.customerName}（冲突：${[...hitPg, ...hitMk].join('/')}）`);
      }
    }
    return conflicts;
  }

  function getFilteredRecords() {
    if (!state.workbook) return [];
    const f = state.filter;
    const q = f.customerQuery.trim().toLowerCase();
    return (state.workbook.records || [])
      .filter((r) => {
        if (f.sheetName && f.sheetName !== '全部' && r.sheetName !== f.sheetName) return false;
        if (f.day !== null && parseDayNum(r.appointmentDay) !== f.day) return false;
        if (q && !(`${r.customerName} ${r.contact} ${r.combinedRemarks}`.toLowerCase().includes(q))) return false;
        if (f.staffName) {
          const all = [...A.splitStaffNames(r.photographer), ...A.splitStaffNames(r.makeupArtist)];
          if (!all.includes(f.staffName)) return false;
        }
        if (f.balanceFilter === 'unpaid' && r.isBalancePaid) return false;
        if (f.balanceFilter === 'paid' && !r.isBalancePaid) return false;
        if (f.onlyAnomaly && (!r.anomalies || r.anomalies.length === 0)) return false;
        return true;
      })
      .sort((a, b) => {
        const da = parseDayNum(a.appointmentDay) || 99;
        const db = parseDayNum(b.appointmentDay) || 99;
        if (da !== db) return da - db;
        return timeToMinutes(a.appointmentTime) - timeToMinutes(b.appointmentTime);
      });
  }

  async function initApp() {
    state.booting = true;
    render();
    try {
      const st = await api('/api/status', null, 'GET');
      state.initialized = !!st.initialized;
      state.displayTitle = st.displayTitle || '橙月档期';
      if (!state.initialized) {
        state.authMode = 'setup';
        state.booting = false;
        render();
        return;
      }
      // 如果后端 Cookie 仍有效，即使本地存储被清空也自动恢复 token
      if (!state.token && st.loggedIn && st.token) {
        saveAuthToken(st.token, state.rememberMe);
      }
      if (state.token || st.loggedIn) {
        await refreshProfile(true);
      }
    } catch (e) {
      showToast(e.message || '连接服务器失败');
    } finally {
      state.booting = false;
      render();
    }
  }

  async function refreshProfile(autoSync) {
    try {
      const p = await callAction('getProfile');
      state.user = p.user;
      state.hasCloudConfig = p.hasCloudConfig;
      state.hasAiConfig = !!p.hasAiConfig;
      state.displayTitle = p.displayTitle || '橙月档期';
      state.todayClaimStats = p.todayClaimStats;
      state.registeredStaff = p.registeredStaff || { photographers: [], makeupArtists: [], customerServices: [] };

      if (state.user.role === 'admin') {
        if (!['overview', 'quick', 'staff', 'filter', 'anomaly', 'admin'].includes(state.activeTab)) {
          state.activeTab = 'overview';
        }
        await loadAdminData();
      } else {
        const allowed = state.user.role === 'editor' ? ['filter', 'quick', 'me'] : ['filter', 'me'];
        if (!allowed.includes(state.activeTab)) state.activeTab = 'filter';
        await loadMyClaims();
      }
      render();
      if (autoSync && state.hasCloudConfig && ['admin', 'editor', 'viewer'].includes(state.user.role)) {
        // 先读取本地缓存秒开渲染，再后台静默拉取最新数据
        try {
          const cached = JSON.parse(localStorage.getItem('om_wb_cache') || 'null');
          if (cached && Array.isArray(cached.records)) {
            state.workbook = cached;
            render();
          }
        } catch (_) {}
        await syncDocs(false, true);
      }
    } catch (e) {
      showToast(e.message);
      render();
    }
  }

  async function loadAdminData() {
    try {
      const [cfgRes, aiRes, usrRes, clmRes] = await Promise.all([
        callAction('adminGetConfig'),
        callAction('adminGetAiConfig'),
        callAction('adminListUsers'),
        callAction('adminListClaims')
      ]);
      state.adminConfig = cfgRes.config;
      if (aiRes && aiRes.aiConfig) state.aiConfig = aiRes.aiConfig;
      state.adminUsers = usrRes.users || [];
      state.adminClaims = clmRes.claims || [];
      state.todayClaimStats = clmRes.todayStats || state.todayClaimStats;
    } catch (_) {}
  }

  async function loadMyClaims() {
    try {
      const res = await callAction('myClaims');
      state.myClaims = res.claims || [];
    } catch (_) {}
  }

  async function syncDocs(force = false, silent = false) {
    if (state.syncing) return;
    state.syncing = true;
    render();
    try {
      const res = await callAction('syncDocs', { force: !!force });
      state.workbook = A.buildWorkbook(res.fileName, res.rawSheets || []);
      try { localStorage.setItem('om_wb_cache', JSON.stringify(state.workbook)); } catch (_) {}
      if (!silent) showToast(`已同步 ${state.workbook.records.length} 条档期`);
    } catch (e) {
      if (!silent || !state.workbook) showToast(e.message || '同步失败');
    } finally {
      state.syncing = false;
      render();
    }
  }

  function copyText(text, tip) {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(text).then(() => showToast(tip || '已复制')).catch(() => fallbackCopy(text, tip));
    } else {
      fallbackCopy(text, tip);
    }
  }
  function fallbackCopy(text, tip) {
    const ta = document.createElement('textarea');
    ta.value = text;
    document.body.appendChild(ta);
    ta.select();
    try { document.execCommand('copy'); showToast(tip || '已复制'); } catch (_) { showToast('复制失败'); }
    document.body.removeChild(ta);
  }

  // ========== 渲染视图 ==========
  function renderAuth() {
    const isSetup = !state.initialized || state.authMode === 'setup';
    const isReg = state.authMode === 'register';
    return `
      <div class="auth-wrap">
        <div class="auth-logo">
          <img src="/images/logo.png" alt="橙月" />
          <h1>橙月 · 档期管理</h1>
          <p>${isSetup ? '首次部署：请创建主账号（管理员）' : (isReg ? '员工注册：提交后需管理员审批开通' : 'NAS 私有服务端 · 安全登录')}</p>
        </div>
        <form class="card" id="authForm" onsubmit="return false;">
          ${isSetup ? `
            <div class="field"><label>管理员姓名</label><input class="input" id="authName" name="username" autocomplete="username" placeholder="例如：主账号 / 店长" /></div>
            <div class="field"><label>登录密码（至少 4 位）</label><input class="input" id="authPwd" name="password" type="password" autocomplete="new-password" placeholder="设置管理员密码" /></div>
            <button type="submit" class="btn primary block" id="btnSetupAdmin">初始化主账号并进入</button>
          ` : `
            <div class="chips" style="margin-bottom:12px;">
              <button type="button" class="chip ${!isReg ? 'active' : ''}" data-authmode="login">账号登录</button>
              <button type="button" class="chip ${isReg ? 'active' : ''}" data-authmode="register">新员工申请</button>
            </div>
            ${isReg ? `
              <div class="field">
                <label>职位（固定选择）</label>
                <div class="chips">
                  ${JOB_TITLES.map((j, idx) => `<button type="button" class="chip ${idx === 0 ? 'active' : ''}" data-regjob="${j}">${j}</button>`).join('')}
                </div>
                <input type="hidden" id="regJob" value="${JOB_TITLES[0]}" />
              </div>
            ` : ''}
            <div class="field"><label>工作人员姓名</label><input class="input" id="authName" name="username" autocomplete="username" value="${esc(!isReg ? state.lastName : '')}" placeholder="输入你的名字（如：阿哲 / 小美）" /></div>
            <div class="field"><label>登录密码</label><input class="input" id="authPwd" name="password" type="password" autocomplete="${isReg ? 'new-password' : 'current-password'}" placeholder="${isReg ? '设置 4 位以上密码' : '输入密码'}" /></div>
            ${!isReg ? `
              <label style="display:flex;align-items:center;gap:8px;margin:4px 0 12px;font-size:13px;cursor:pointer;user-select:none;">
                <input type="checkbox" id="authRemember" ${state.rememberMe ? 'checked' : ''} style="width:16px;height:16px;accent-color:var(--accent);" />
                <span>记住账号并自动登录（365 天免密）</span>
              </label>
            ` : ''}
            <button type="submit" class="btn primary block" id="${isReg ? 'btnRegister' : 'btnLogin'}">${isReg ? '提交权限申请' : '登录'}</button>
          `}
        </form>
      </div>
    `;
  }

  function renderPendingWall() {
    const u = state.user;
    return `
      <div class="auth-wrap">
        <div class="auth-logo">
          <img src="/images/logo.png" alt="橙月" />
          <h1>${esc(u.name)}（${esc(u.jobTitle || '未设职位')}）</h1>
          <p>${u.role === 'disabled' ? '该账号已被管理员禁用' : '权限申请已提交，等待管理员审批开通'}</p>
        </div>
        <div class="card" style="display:flex;flex-direction:column;gap:10px;">
          <button class="btn primary block" id="btnRecheck">刷新审批状态</button>
          <button class="btn block" id="btnLogout">退出登录</button>
        </div>
      </div>
    `;
  }

  function renderTopbar() {
    const u = state.user;
    const isAdmin = u.role === 'admin';
    return `
      <div class="topbar">
        <div class="brand">
          <img src="/images/logo.png" alt="橙月" />
          <div style="min-width:0">
            <div class="brand-title">${esc(state.displayTitle)}</div>
            <div class="brand-sub">${esc(u.name)} · ${ROLE_LABELS[u.role] || u.role}${state.workbook ? ` · ${state.workbook.records.length}单` : ''}</div>
          </div>
        </div>
        <div class="top-actions">
          <button class="btn sm primary" id="btnOpenAi">AI 助手</button>
          <button class="btn sm" id="btnSync" ${state.syncing ? 'disabled' : ''}>${state.syncing ? '同步中…' : '同步'}</button>
          ${isAdmin ? `<button class="btn sm" id="btnCycleTheme" title="切换黑白主题">${state.theme === 'dark' ? '深色' : (state.theme === 'light' ? '浅色' : '跟随')}</button>` : ''}
        </div>
      </div>
    `;
  }

  function renderOverview() {
    if (!state.workbook) {
      return `<div class="card"><div class="empty-tip">${state.hasCloudConfig ? '点击右上角「同步」拉取腾讯文档档期数据' : '请先到「管理」页绑定腾讯文档凭证'}</div></div>`;
    }
    const tot = A.summarize(state.workbook.records);
    const months = A.monthlyStats(state.workbook);
    const maxOrders = Math.max(1, ...months.map((m) => m.orderCount));
    const cs = state.todayClaimStats;
    const unpaidRecords = (state.workbook.records || []).filter((r) => !r.isBalancePaid);
    const unpaidSum = unpaidRecords.reduce((acc, r) => acc + (r.balance || 0), 0);
    const anomalyCount = (state.workbook.records || []).filter((r) => r.anomalies && r.anomalies.length > 0).length;

    return `
      ${cs && (cs.pendingTotal > 0 || cs.todaySubmitted > 0) ? `
        <div class="card">
          <div class="card-head">
            <div class="card-title">今日员工认领动态</div>
            <button class="btn sm primary" data-gotab="admin">去处理</button>
          </div>
          <div class="grid-4">
            <div class="stat-box"><div class="stat-label">待确认</div><div class="stat-val">${cs.pendingTotal}</div></div>
            <div class="stat-box"><div class="stat-label">今日上报</div><div class="stat-val">${cs.todaySubmitted}</div></div>
            <div class="stat-box"><div class="stat-label">今日通过</div><div class="stat-val">${cs.todayApproved}</div></div>
            <div class="stat-box"><div class="stat-label">今日驳回</div><div class="stat-val">${cs.todayRejected}</div></div>
          </div>
        </div>
      ` : ''}
      <div class="card">
        <div class="card-head">
          <div class="card-title">全年度营收汇总</div>
          <button class="btn sm" id="btnCopyReport">复制汇总</button>
        </div>
        <div class="grid-2">
          <div class="stat-box"><div class="stat-label">总订单</div><div class="stat-val">${tot.orderCount} 单</div></div>
          <div class="stat-box"><div class="stat-label">总额合计</div><div class="stat-val">¥${tot.revenueText}</div></div>
          <div class="stat-box"><div class="stat-label">定金合计</div><div class="stat-val">¥${tot.depositText}</div></div>
          <div class="stat-box"><div class="stat-label">尾款合计</div><div class="stat-val">¥${tot.balanceText}</div></div>
        </div>
        <div class="grid-2" style="margin-top:10px;">
          <div class="stat-box" style="cursor:pointer;" id="btnJumpUnpaid">
            <div class="stat-label">未结清尾款（点此查看）</div>
            <div class="stat-val">${unpaidRecords.length}单 · ¥${A.fmtMoney(unpaidSum)}</div>
          </div>
          <div class="stat-box" style="cursor:pointer;" data-gotab="anomaly">
            <div class="stat-label">待处理异常订单（点此核查）</div>
            <div class="stat-val">${anomalyCount} 单</div>
          </div>
        </div>
      </div>
      <div class="card">
        <div class="card-head"><div class="card-title">月度订单分布</div></div>
        ${months.map((m) => `
          <div class="bar-row">
            <div class="bar-head">
              <span><strong>${esc(m.sheetName)}</strong> · ${m.orderCount}单</span>
              <span class="muted">¥${m.revenueText}</span>
            </div>
            <div class="bar-track"><div class="bar-fill" style="width:${m.orderCount ? Math.max(4, Math.round((m.orderCount / maxOrders) * 100)) : 0}%"></div></div>
          </div>
        `).join('')}
      </div>
    `;
  }

  function renderQuickAdd() {
    const q = state.quick;
    const pgs = getKnownStaff('photographer');
    const mks = getKnownStaff('makeupArtist');
    const conflicts = findTimeConflicts(q.targetSheetName, q.appointmentDay, q.appointmentTime, q.photographer, q.makeupArtist);

    return `
      <div class="card">
        <div class="card-head">
          <div class="card-title">模糊文本快录（输入自动实时解析）</div>
          <button class="btn sm" id="btnPasteParse">粘贴并解析</button>
        </div>
        <textarea class="textarea" id="qRaw" placeholder="例如：王先生 5/12 14:00 13800138000 定金200 尾款699 阿哲 小美 婚纱外景">${esc(q.rawText)}</textarea>
        <div class="chips" style="margin-top:8px;">
          <button type="button" class="chip" data-sample="林小姐 ${TODAY_MONTH}/${TODAY_DAY} 14:00 13800138000 定金300 尾款899 个人写真">示例1：标准预约</button>
          <button type="button" class="chip" data-sample="陈先生 ${TODAY_MONTH}/${TODAY_DAY} 10:30 定金500 尾款1500 婚纱外景">示例2：简短快录</button>
        </div>
        <div style="display:flex;gap:8px;margin-top:8px;">
          <button class="btn primary block" id="btnAiParseQuick" ${state.aiParsing ? 'disabled' : ''}>${state.aiParsing ? 'AI 解析中…' : 'AI 深度解析（听懂聊天记录）'}</button>
          <button class="btn" id="btnParseQuick">本地解析</button>
          <button class="btn" id="btnClearQuick">清空</button>
        </div>
      </div>

      ${state.aiBatchItems && state.aiBatchItems.length > 1 ? `
        <div class="card">
          <div class="card-head">
            <div class="card-title">AI 批量识别到 ${state.aiBatchItems.length} 条订单</div>
            <div style="display:flex;gap:6px;">
              <button class="btn sm primary" id="btnBatchWriteAll">一键全部写入文档</button>
              <button class="btn sm" id="btnBatchClear">取消</button>
            </div>
          </div>
          ${state.aiBatchItems.map((it, idx) => `
            <div class="order-item">
              <div class="row-between">
                <strong>${idx + 1}. ${esc(it.customerName || '未填姓名')} · ${esc(it.targetSheetName)} ${esc(it.appointmentDay)} ${esc(it.appointmentTime)}</strong>
                <button class="btn sm" data-batchfill="${idx}">填入下方微调</button>
              </div>
              <div class="order-meta">
                <span>定金 ¥${esc(it.deposit || '0')} · 尾款 ¥${esc(it.balance || '0')} · 总额 ¥${esc(it.totalAmount || '0')}</span>
                <span>摄:${esc(it.photographer || '-')} 妆:${esc(it.makeupArtist || '-')}</span>
                ${it.preRemark ? `<span>注:${esc(it.preRemark)}</span>` : ''}
              </div>
            </div>
          `).join('')}
        </div>
      ` : ''}

      ${conflicts.length ? `<div class="warn-box"><strong>时间冲突提醒（±2小时内）：</strong><br/>${conflicts.map(esc).join('<br/>')}</div>` : ''}

      <div class="card">
        <div class="card-head"><div class="card-title">核对并写入腾讯文档</div></div>
        <div class="grid-2">
          <div class="field">
            <label>目标月份</label>
            <select class="select" id="qSheet">
              ${MONTHS.map((m) => `<option value="${m}" ${q.targetSheetName === m ? 'selected' : ''}>${m}</option>`).join('')}
            </select>
          </div>
          <div class="field"><label>客人姓名</label><input class="input" id="qCustomer" value="${esc(q.customerName)}" /></div>
          <div class="field"><label>联系方式</label><input class="input" id="qContact" value="${esc(q.contact)}" /></div>
          <div class="field"><label>预约日期</label><input class="input" id="qDay" value="${esc(q.appointmentDay)}" placeholder="如 5月12日" /></div>
          <div class="field"><label>预约时间</label><input class="input" id="qTime" value="${esc(q.appointmentTime)}" placeholder="如 14:00" /></div>
          <div class="field">
            <label>尾款状态</label>
            <select class="select" id="qStatus">
              <option value="未结清" ${q.balanceStatus !== '已结清' ? 'selected' : ''}>未结清</option>
              <option value="已结清" ${q.balanceStatus === '已结清' ? 'selected' : ''}>已结清</option>
            </select>
          </div>
          <div class="field"><label>定金</label><input class="input" id="qDeposit" type="number" step="0.01" value="${esc(q.deposit)}" /></div>
          <div class="field"><label>尾款</label><input class="input" id="qBalance" type="number" step="0.01" value="${esc(q.balance)}" /></div>
        </div>
        <div class="field"><label>总额（输入定金/尾款自动计算）</label><input class="input" id="qTotal" type="number" step="0.01" value="${esc(q.totalAmount)}" /></div>

        <div class="field">
          <label>摄影师（点标签快速添加，多人用 / 分隔）</label>
          <input class="input" id="qPg" value="${esc(q.photographer)}" />
          ${pgs.length ? `<div class="chips" style="margin-top:6px;">${pgs.map((n) => `<button type="button" class="chip" data-pickpg="${esc(n)}">${esc(n)}</button>`).join('')}</div>` : ''}
        </div>
        <div class="field">
          <label>化妆师（点标签快速添加，多人用 / 分隔）</label>
          <input class="input" id="qMk" value="${esc(q.makeupArtist)}" />
          ${mks.length ? `<div class="chips" style="margin-top:6px;">${mks.map((n) => `<button type="button" class="chip" data-pickmk="${esc(n)}">${esc(n)}</button>`).join('')}</div>` : ''}
        </div>
        <div class="field"><label>备注</label><input class="input" id="qPreRemark" value="${esc(q.preRemark)}" /></div>
        <button class="btn primary block" id="btnSubmitQuick">写入腾讯文档</button>
      </div>
    `;
  }

  function renderStaff() {
    if (!state.workbook) return `<div class="card"><div class="empty-tip">请先同步数据</div></div>`;
    const role = state.staffTabRole;
    const stats = A.staffStats(state.workbook, role);
    return `
      <div class="card">
        <div class="chips" style="margin-bottom:12px;">
          <button class="chip ${role === 'photographer' ? 'active' : ''}" data-staffrole="photographer">摄影师统计</button>
          <button class="chip ${role === 'makeupArtist' ? 'active' : ''}" data-staffrole="makeupArtist">化妆师统计</button>
        </div>
        <p class="muted" style="margin:0 0 12px;">同单多人服务时，每人各记 1 单并平分金额；同一人重复出现合并归入本人名下。</p>
        ${!stats.length ? '<div class="empty-tip">暂无人员统计数据</div>' : stats.map((s) => `
          <div class="bar-row">
            <div class="bar-head">
              <span><strong>${esc(s.name)}</strong> · ${s.orderCount} 单</span>
              <span>总额 ¥${s.revenueText}（定金 ¥${s.depositText} / 尾款 ¥${s.balanceText}）</span>
            </div>
            <div class="bar-track"><div class="bar-fill" style="width:${s.barPercent}%"></div></div>
          </div>
        `).join('')}
      </div>
    `;
  }

  function renderCalendar(sheetName) {
    const f = state.filter;
    const year = f.calYear;
    const month = f.calMonth;
    const firstDow = new Date(year, month - 1, 1).getDay();
    const daysInMonth = new Date(year, month, 0).getDate();

    const dayCounts = {};
    if (state.workbook) {
      const targetSheet = `${month}月`;
      (state.workbook.records || []).forEach((r) => {
        if (r.sheetName !== targetSheet) return;
        const d = parseDayNum(r.appointmentDay);
        if (d) dayCounts[d] = (dayCounts[d] || 0) + 1;
      });
    }

    const cells = [];
    for (let i = 0; i < firstDow; i++) cells.push('<div class="cal-cell empty"></div>');
    for (let d = 1; d <= daysInMonth; d++) {
      const active = f.sheetName === `${month}月` && f.day === d;
      cells.push(`
        <div class="cal-cell ${active ? 'active' : ''}" data-calday="${d}">
          ${d}
          ${dayCounts[d] ? '<div class="cal-dot"></div>' : ''}
        </div>
      `);
    }

    return `
      <div class="card">
        <div class="row-between" style="margin-bottom:8px;">
          <div class="card-title">${year}年 ${month}月</div>
          <div style="display:flex;gap:6px;">
            <button class="btn sm" id="btnCalToday">今天</button>
            <button class="btn sm ${f.day === null ? 'primary' : ''}" id="btnCalAll">不限日期</button>
          </div>
        </div>
        <div class="cal-grid">
          ${['日', '一', '二', '三', '四', '五', '六'].map((w) => `<div class="cal-head">${w}</div>`).join('')}
          ${cells.join('')}
        </div>
      </div>
    `;
  }

  function renderFilter() {
    const f = state.filter;
    const isAdmin = state.user.role === 'admin';
    const canEdit = isAdmin || state.user.role === 'editor';
    const list = getFilteredRecords();
    const staffList = getAllFilterStaff();

    return `
      <div class="card">
        <div class="chips" style="margin-bottom:10px;">
          <button class="chip ${f.sheetName === '全部' ? 'active' : ''}" data-fmonth="全部">全部月份</button>
          ${MONTHS.map((m) => `<button class="chip ${f.sheetName === m ? 'active' : ''}" data-fmonth="${m}">${m}</button>`).join('')}
        </div>
        <div class="row-between" style="margin-bottom:10px;flex-wrap:wrap;">
          <div style="display:flex;gap:6px;align-items:center;">
            <button class="btn sm ${f.showCalendar ? 'primary' : ''}" id="btnToggleCal">
              ${f.day !== null ? `${f.sheetName}${f.day}日` : `${f.sheetName}·不限日`} ▾
            </button>
            <button class="btn sm" id="btnJumpToday">今天</button>
            ${f.day !== null ? '<button class="btn sm" id="btnClearDay">不限日</button>' : ''}
          </div>
          <div style="display:flex;gap:6px;">
            <button class="btn sm" id="btnCopySchedule">复制名单</button>
          </div>
        </div>
        <div class="field" style="margin-bottom:8px;">
          <input class="input" id="fCustomer" placeholder="输入客人姓名 / 电话 / 备注搜索…" value="${esc(f.customerQuery)}" />
        </div>
        <div class="chips" style="margin-bottom:8px;">
          <button class="chip ${!f.staffName ? 'active' : ''}" data-fstaff="">全部员工</button>
          ${staffList.map((n) => `<button class="chip ${f.staffName === n ? 'active' : ''}" data-fstaff="${esc(n)}">${esc(n)}</button>`).join('')}
        </div>
        ${isAdmin ? `
          <div class="chips">
            <button class="chip ${f.balanceFilter === 'all' ? 'active' : ''}" data-fbal="all">全部状态</button>
            <button class="chip ${f.balanceFilter === 'unpaid' ? 'active' : ''}" data-fbal="unpaid">未结清</button>
            <button class="chip ${f.balanceFilter === 'paid' ? 'active' : ''}" data-fbal="paid">已结清</button>
            <button class="chip ${f.onlyAnomaly ? 'active' : ''}" id="btnToggleAnomaly">仅看异常</button>
          </div>
        ` : ''}
      </div>

      ${f.showCalendar ? renderCalendar(f.sheetName) : ''}

      ${isAdmin && list.length ? (() => {
        const sub = A.summarizeForStaff(list, f.staffName, f.staffRole);
        return `
          <div class="summary-bar">
            <span>筛选小计${f.staffName ? `（${esc(f.staffName)}·平分口径）` : ''}：<strong>${sub.orderCount} 单</strong></span>
            <span>总额 <strong>¥${sub.revenueText}</strong>（定金 ¥${sub.depositText} / 尾款 ¥${sub.balanceText}）</span>
          </div>
        `;
      })() : `
        <div class="row-between" style="padding:0 2px;">
          <span class="muted">共 ${list.length} 单（按预约时间排列）</span>
        </div>
      `}

      ${!list.length ? '<div class="card"><div class="empty-tip">当前筛选条件下暂无档期</div></div>' : list.map((r) => {
        const exp = !!state.expandedIds[r.id];
        return `
          <div class="order-item">
            <div class="order-row1" data-expand="${esc(r.id)}">
              <div>
                <span class="order-name">${esc(r.customerName || '未填姓名')}</span>
                <span class="muted" style="margin-left:6px;">${esc(r.sheetName)} ${esc(r.appointmentDay || '未填日')} ${esc(r.appointmentTime || '')}</span>
              </div>
              <span class="badge ${r.isBalancePaid ? 'ok' : ''}">${esc(r.balanceStatus)}</span>
            </div>
            <div class="order-meta">
              <span>摄：${esc(r.photographer || '待定')}</span>
              <span>妆：${esc(r.makeupArtist || '待定')}</span>
              ${isAdmin ? `<span>总额 ¥${r.totalText}</span>` : ''}
            </div>
            ${exp ? `
              <div class="order-detail">
                <div>联系方式：${r.contact ? `<a href="tel:${esc(r.contact)}" style="color:inherit;font-weight:600;">${esc(r.contact)}</a> <button class="btn sm" data-copy="${esc(r.contact)}">复制</button>` : '未填写'}</div>
                ${isAdmin ? `<div>金额：定金 ¥${r.depositText} · 尾款 ¥${r.balanceText} · 总额 ¥${r.totalText}</div>` : ''}
                ${r.combinedRemarks ? `<div>备注：${esc(r.combinedRemarks)}</div>` : ''}
                <div class="order-actions">
                  ${canEdit ? `<button class="btn sm" data-togglebal="${esc(r.id)}">设为${r.isBalancePaid ? '未结清' : '已结清'}</button>` : ''}
                  ${isAdmin ? `<button class="btn sm primary" data-editorder="${esc(r.id)}">编辑 / 改期</button>` : ''}
                  ${!isAdmin ? `
                    <button class="btn sm primary" data-claim="${esc(r.id)}" data-claimrole="photographer">认领摄影师</button>
                    <button class="btn sm primary" data-claim="${esc(r.id)}" data-claimrole="makeupArtist">认领化妆师</button>
                  ` : ''}
                </div>
              </div>
            ` : ''}
          </div>
        `;
      }).join('')}
    `;
  }

  function renderAnomaly() {
    if (!state.workbook) return `<div class="card"><div class="empty-tip">请先同步数据</div></div>`;
    const list = (state.workbook.records || []).filter((r) => r.anomalies && r.anomalies.length > 0);
    return `
      <div class="card">
        <div class="card-head"><div class="card-title">数据异常巡检（${list.length} 单）</div></div>
        ${!list.length ? '<div class="empty-tip">全部档期数据完整，无异常</div>' : list.map((r) => `
          <div class="order-item">
            <div class="row-between">
              <strong>${esc(r.customerName || '未填姓名')} · ${esc(r.sheetName)} 第${r.rowNumber}行</strong>
              <button class="btn sm" data-editorder="${esc(r.id)}">修复</button>
            </div>
            <div class="order-meta" style="margin-top:6px;">
              ${r.anomalies.map((a) => `<span class="badge danger">${esc(a)}</span>`).join('')}
            </div>
          </div>
        `).join('')}
      </div>
    `;
  }

  function renderAdmin() {
    const c = state.adminConfig;
    const cs = state.todayClaimStats || { pendingTotal: 0, todaySubmitted: 0, todayApproved: 0, todayRejected: 0 };
    const pendingClaims = state.adminClaims.filter((x) => x.status === 'pending');

    return `
      <div class="card">
        <div class="card-head">
          <div class="card-title">员工服务认领审核</div>
          ${pendingClaims.length ? `<button class="btn sm primary" id="btnApproveAll">一键全部确认 (${pendingClaims.length})</button>` : ''}
        </div>
        <div class="grid-4" style="margin-bottom:10px;">
          <div class="stat-box"><div class="stat-label">待确认</div><div class="stat-val">${cs.pendingTotal}</div></div>
          <div class="stat-box"><div class="stat-label">今日上报</div><div class="stat-val">${cs.todaySubmitted}</div></div>
          <div class="stat-box"><div class="stat-label">今日通过</div><div class="stat-val">${cs.todayApproved}</div></div>
          <div class="stat-box"><div class="stat-label">今日驳回</div><div class="stat-val">${cs.todayRejected}</div></div>
        </div>
        ${!state.adminClaims.length ? '<div class="muted">暂无员工认领上报</div>' : state.adminClaims.slice(0, 20).map((cl) => `
          <div class="order-item">
            <div class="row-between">
              <strong>${esc(cl.staffName)} 认领 ${cl.staffRole === 'photographer' ? '摄影师' : '化妆师'}</strong>
              <span class="badge ${cl.status === 'approved' ? 'ok' : (cl.status === 'rejected' ? 'danger' : '')}">
                ${cl.status === 'pending' ? '待确认' : (cl.status === 'approved' ? '已写入' : '已驳回')}
              </span>
            </div>
            <div class="order-meta">${esc(cl.sheetName)} ${esc(cl.appointmentDay)} · 客人：${esc(cl.customerName)}</div>
            ${cl.status === 'pending' ? `
              <div class="order-actions">
                <button class="btn sm primary" data-revclaim="${esc(cl._id)}" data-approve="1">确认并写入文档</button>
                <button class="btn sm danger" data-revclaim="${esc(cl._id)}" data-approve="0">驳回</button>
              </div>
            ` : ''}
          </div>
        `).join('')}
      </div>

      <div class="card">
        <div class="card-head">
          <div class="card-title">成员权限与姓名管理（${state.adminUsers.length}人）</div>
          <button class="btn sm" id="btnRefreshAdmin">刷新</button>
        </div>
        ${state.adminUsers.map((u) => {
          const isSelf = state.user && u._id === state.user._id;
          const roleOpts = u.role === 'admin'
            ? [['viewer', '仅查看'], ['editor', '查看+编辑'], ['admin', '管理员']]
            : [['viewer', '仅查看'], ['editor', '查看+编辑'], ['admin', '管理员'], ['disabled', '禁用']];
          return `
            <div class="order-item">
              <div class="row-between">
                <div>
                  <strong>${esc(u.name)}</strong>
                  <span class="muted" style="margin-left:6px;">${esc(u.jobTitle || '未设职位')}</span>
                </div>
                <button class="btn sm" data-edituser="${esc(u._id)}">编辑资料/密码</button>
              </div>
              <div class="grid-2" style="margin-top:8px;">
                <select class="select" data-seljob="${esc(u._id)}">
                  ${JOB_TITLES.map((j) => `<option value="${j}" ${u.jobTitle === j ? 'selected' : ''}>职位：${j}</option>`).join('')}
                </select>
                ${isSelf ? `
                  <div class="select" style="display:flex;align-items:center;opacity:0.7;">权限：管理员（当前）</div>
                ` : `
                  <select class="select" data-selrole="${esc(u._id)}">
                    ${u.role === 'pending' ? '<option value="pending" selected>权限：待审批</option>' : ''}
                    ${roleOpts.map(([rv, rl]) => `<option value="${rv}" ${u.role === rv ? 'selected' : ''}>权限：${rl}</option>`).join('')}
                  </select>
                `}
              </div>
            </div>
          `;
        }).join('')}
      </div>

      <div class="card">
        <div class="card-head"><div class="card-title">腾讯文档 API 绑定（仅存 NAS 本地）</div></div>
        <div class="field"><label>表格名称</label><input class="input" id="cfgTitle" value="${esc(c.displayTitle)}" /></div>
        <div class="field"><label>腾讯文档链接</label><input class="input" id="cfgLink" value="${esc(c.documentInput)}" placeholder="https://docs.qq.com/sheet/..." /></div>
        <div class="field"><label>Client-Id</label><input class="input" id="cfgClientId" value="${esc(c.clientId)}" /></div>
        <div class="field"><label>Open-Id</label><input class="input" id="cfgOpenId" value="${esc(c.openId)}" /></div>
        <div class="field"><label>Access-Token</label><input class="input" id="cfgToken" value="${esc(c.accessToken)}" /></div>
        <div class="field"><label>Client-Secret（选填，用于 1 年自动续期）</label><input class="input" id="cfgSecret" value="${esc(c.clientSecret)}" /></div>
        <div class="field"><label>Refresh-Token（选填，用于 1 年自动续期）</label><input class="input" id="cfgRefresh" value="${esc(c.refreshToken)}" /></div>
        <button class="btn primary block" id="btnSaveConfig">保存并同步腾讯文档</button>
      </div>

      <div class="card">
        <div class="card-head"><div class="card-title">AI 大模型配置（通用 OpenAI 兼容接口）</div></div>
        <div class="chips" style="margin-bottom:10px;">
          <button type="button" class="chip ${state.aiConfig.provider === 'deepseek' ? 'active' : ''}" data-aipreset="deepseek">DeepSeek（推荐）</button>
          <button type="button" class="chip ${state.aiConfig.provider === 'zhipu' ? 'active' : ''}" data-aipreset="zhipu">智谱（免费模型）</button>
          <button type="button" class="chip ${state.aiConfig.provider === 'qwen' ? 'active' : ''}" data-aipreset="qwen">通义千问</button>
          <button type="button" class="chip ${state.aiConfig.provider === 'moonshot' ? 'active' : ''}" data-aipreset="moonshot">Kimi</button>
          <button type="button" class="chip ${state.aiConfig.provider === 'custom' ? 'active' : ''}" data-aipreset="custom">自定义</button>
        </div>
        <div class="field"><label>API 地址（Base URL）</label><input class="input" id="aiBaseUrl" value="${esc(state.aiConfig.baseUrl)}" placeholder="https://api.deepseek.com/v1" /></div>
        <div class="field"><label>模型名称（Model）</label><input class="input" id="aiModel" value="${esc(state.aiConfig.model)}" placeholder="deepseek-chat" /></div>
        <div class="field"><label>API Key（仅存 NAS 本地，绝不外泄）</label><input class="input" id="aiKey" type="password" value="${esc(state.aiConfig.apiKey)}" placeholder="sk-..." /></div>
        <div style="display:flex;gap:8px;">
          <button class="btn primary block" id="btnSaveAiConfig">保存 AI 配置</button>
          <button class="btn" id="btnTestAiConfig">测试连接</button>
        </div>
      </div>

      <div class="card">
        <button class="btn block danger" id="btnLogout">退出登录</button>
      </div>
    `;
  }

  function renderMe() {
    const u = state.user;
    return `
      <div class="card">
        <div class="card-head"><div class="card-title">我的账号</div></div>
        <div>姓名：<strong>${esc(u.name)}</strong></div>
        <div class="muted" style="margin-top:4px;">职位：${esc(u.jobTitle || '未设置')} · 权限：${ROLE_LABELS[u.role] || u.role}</div>
        <div class="chips" style="margin-top:12px;">
          <button class="chip ${state.theme === 'system' ? 'active' : ''}" data-settheme="system">跟随系统</button>
          <button class="chip ${state.theme === 'light' ? 'active' : ''}" data-settheme="light">浅色（白）</button>
          <button class="chip ${state.theme === 'dark' ? 'active' : ''}" data-settheme="dark">深色（黑）</button>
        </div>
      </div>

      <div class="card">
        <div class="card-head">
          <div class="card-title">我的服务认领记录</div>
          <button class="btn sm" id="btnRefreshMyClaims">刷新</button>
        </div>
        ${!state.myClaims.length ? '<div class="empty-tip">暂无认领记录，可在「档期认领」展开订单后上报</div>' : state.myClaims.map((cl) => `
          <div class="order-item">
            <div class="row-between">
              <strong>${esc(cl.customerName)}（${cl.staffRole === 'photographer' ? '摄影师' : '化妆师'}）</strong>
              <span class="badge ${cl.status === 'approved' ? 'ok' : (cl.status === 'rejected' ? 'danger' : '')}">
                ${cl.status === 'pending' ? '待管理员确认' : (cl.status === 'approved' ? '已写入文档' : '已驳回')}
              </span>
            </div>
            <div class="order-meta">${esc(cl.sheetName)} ${esc(cl.appointmentDay)}</div>
          </div>
        `).join('')}
      </div>

      <div class="card">
        <div class="card-head"><div class="card-title">AI 大模型配置（通用 OpenAI 兼容接口）</div></div>
        <div class="chips" style="margin-bottom:10px;">
          <button type="button" class="chip ${state.aiConfig.provider === 'deepseek' ? 'active' : ''}" data-aipreset="deepseek">DeepSeek（推荐）</button>
          <button type="button" class="chip ${state.aiConfig.provider === 'zhipu' ? 'active' : ''}" data-aipreset="zhipu">智谱（免费模型）</button>
          <button type="button" class="chip ${state.aiConfig.provider === 'qwen' ? 'active' : ''}" data-aipreset="qwen">通义千问</button>
          <button type="button" class="chip ${state.aiConfig.provider === 'moonshot' ? 'active' : ''}" data-aipreset="moonshot">Kimi</button>
          <button type="button" class="chip ${state.aiConfig.provider === 'custom' ? 'active' : ''}" data-aipreset="custom">自定义</button>
        </div>
        <div class="field"><label>API 地址（Base URL）</label><input class="input" id="aiBaseUrl" value="${esc(state.aiConfig.baseUrl)}" placeholder="https://api.deepseek.com/v1" /></div>
        <div class="field"><label>模型名称（Model）</label><input class="input" id="aiModel" value="${esc(state.aiConfig.model)}" placeholder="deepseek-chat" /></div>
        <div class="field"><label>API Key（仅存 NAS 本地，绝不外泄）</label><input class="input" id="aiKey" type="password" value="${esc(state.aiConfig.apiKey)}" placeholder="sk-..." /></div>
        <div style="display:flex;gap:8px;">
          <button class="btn primary block" id="btnSaveAiConfig">保存 AI 配置</button>
          <button class="btn" id="btnTestAiConfig">测试连接</button>
        </div>
      </div>

      <div class="card">
        <button class="btn block danger" id="btnLogout">退出登录</button>
      </div>
    `;
  }

  function renderEditOrderModal() {
    const r = state.editingRecord;
    if (!r) return '';
    return `
      <div class="modal-mask" id="modalMask">
        <div class="modal-sheet">
          <div class="card-head">
            <div class="card-title">编辑订单（${esc(r.sheetName)} 第${r.rowNumber}行）</div>
            <button class="btn sm" id="btnCloseModal">关闭</button>
          </div>
          <div class="grid-2">
            <div class="field">
              <label>所在月份（改此项自动跨月改期）</label>
              <select class="select" id="edTargetSheet">
                ${MONTHS.map((m) => `<option value="${m}" ${(r.targetSheetName || r.sheetName) === m ? 'selected' : ''}>${m}</option>`).join('')}
              </select>
            </div>
            <div class="field"><label>客人姓名</label><input class="input" id="edCustomer" value="${esc(r.customerName)}" /></div>
            <div class="field"><label>联系方式</label><input class="input" id="edContact" value="${esc(r.contact)}" /></div>
            <div class="field"><label>预约日期</label><input class="input" id="edDay" value="${esc(r.appointmentDay)}" /></div>
            <div class="field"><label>预约时间</label><input class="input" id="edTime" value="${esc(r.appointmentTime)}" /></div>
            <div class="field">
              <label>尾款状态</label>
              <select class="select" id="edStatus">
                <option value="未结清" ${r.balanceStatus !== '已结清' ? 'selected' : ''}>未结清</option>
                <option value="已结清" ${r.balanceStatus === '已结清' ? 'selected' : ''}>已结清</option>
              </select>
            </div>
            <div class="field"><label>定金</label><input class="input" id="edDeposit" type="number" step="0.01" value="${esc(r.deposit)}" /></div>
            <div class="field"><label>尾款</label><input class="input" id="edBalance" type="number" step="0.01" value="${esc(r.balance)}" /></div>
            <div class="field"><label>总额</label><input class="input" id="edTotal" type="number" step="0.01" value="${esc(r.effectiveTotal)}" /></div>
            <div class="field"><label>摄影师</label><input class="input" id="edPg" value="${esc(r.photographer)}" /></div>
            <div class="field"><label>化妆师</label><input class="input" id="edMk" value="${esc(r.makeupArtist)}" /></div>
            <div class="field"><label>备注</label><input class="input" id="edRemark" value="${esc(r.preRemark)}" /></div>
          </div>
          <div style="display:flex;gap:8px;margin-top:10px;">
            <button class="btn primary block" id="btnSaveOrder">保存并同步文档</button>
            <button class="btn danger" id="btnCancelOrder">退单清空</button>
          </div>
        </div>
      </div>
    `;
  }

  function renderEditUserModal() {
    const u = state.editingUser;
    if (!u) return '';
    return `
      <div class="modal-mask" id="modalMask">
        <div class="modal-sheet">
          <div class="card-head">
            <div class="card-title">编辑成员资料</div>
            <button class="btn sm" id="btnCloseModal">关闭</button>
          </div>
          <div class="field"><label>工作人员姓名</label><input class="input" id="euName" value="${esc(u.name)}" /></div>
          <div class="field">
            <label>职位</label>
            <select class="select" id="euJob">
              ${JOB_TITLES.map((j) => `<option value="${j}" ${u.jobTitle === j ? 'selected' : ''}>${j}</option>`).join('')}
            </select>
          </div>
          <div class="field"><label>重置登录密码（留空则不修改）</label><input class="input" id="euPwd" type="password" placeholder="输入 4 位以上新密码" /></div>
          <button class="btn primary block" id="btnSaveUser">保存修改</button>
        </div>
      </div>
    `;
  }

  function renderAiChatModal() {
    if (!state.aiModalOpen) return '';
    const isAdmin = state.user && state.user.role === 'admin';
    const quickPrompts = isAdmin
      ? [
          '汇总今天和明天的全部排班安排',
          '列出目前所有未结清尾款的客人及总金额',
          '生成本月的经营简报和排班建议',
          '帮我写一段温柔专业的明日拍摄微信提醒话术'
        ]
      : [
          `查一下我（${state.user.name}）近期的排班安排`,
          '汇总今天的全部客人排班表',
          '帮我写一段温柔的拍照前温馨提醒微信话术',
          '帮我写一段成片已修好通知客人选片的微信话术'
        ];

    return `
      <div class="modal-mask" id="aiModalMask">
        <div class="modal-sheet">
          <div class="card-head">
            <div class="card-title">橙月 AI 档期助理</div>
            <div style="display:flex;gap:6px;">
              ${state.aiMessages.length ? '<button class="btn sm" id="btnClearAiChat">清空</button>' : ''}
              <button class="btn sm" id="btnCloseAiModal">关闭</button>
            </div>
          </div>
          ${!state.hasAiConfig ? `
            <div class="warn-box" style="margin-bottom:10px;">
              ${isAdmin ? '尚未配置大模型 API Key，请先到「管理」页填入 DeepSeek / 智谱 / 通义千问 Key 即可开启。' : '管理员尚未开启 AI 大模型配置，请联系管理员在「管理」页配置。'}
            </div>
          ` : ''}
          <div class="chips" style="margin-bottom:8px;">
            ${quickPrompts.map((p) => `<button type="button" class="chip" data-aiprompt="${esc(p)}">${esc(p)}</button>`).join('')}
          </div>
          <div class="chat-list" id="aiChatList">
            ${!state.aiMessages.length ? '<div class="empty-tip" style="padding:18px 8px;">直接提问排班、空档、尾款或让 AI 帮你写微信提醒话术</div>' : state.aiMessages.map((m, idx) => `
              <div class="chat-msg ${m.role}">
                <div>${esc(m.content)}</div>
                ${m.role === 'assistant' ? `<div style="margin-top:6px;text-align:right;"><button class="btn sm" data-copyai="${idx}">复制</button></div>` : ''}
              </div>
            `).join('')}
            ${state.aiSending ? '<div class="chat-msg assistant">思考中…</div>' : ''}
          </div>
          <div class="chat-input-row">
            <input class="input" id="aiQuestionInput" placeholder="输入问题，例如：这周六谁有空？" ${state.aiSending ? 'disabled' : ''} />
            <button class="btn primary" id="btnSendAiChat" ${state.aiSending ? 'disabled' : ''}>发送</button>
          </div>
        </div>
      </div>
    `;
  }

  function renderTabbar() {
    const isAdmin = state.user.role === 'admin';
    const anomalyCount = state.workbook ? (state.workbook.records || []).filter((r) => r.anomalies && r.anomalies.length > 0).length : 0;
    const pendingClaims = (state.todayClaimStats && state.todayClaimStats.pendingTotal) || 0;
    const tabs = isAdmin
      ? [
          { id: 'overview', label: '总览' },
          { id: 'quick', label: '快录' },
          { id: 'staff', label: '人员' },
          { id: 'filter', label: '筛选' },
          { id: 'anomaly', label: '异常', badge: anomalyCount },
          { id: 'admin', label: '管理', badge: pendingClaims }
        ]
      : (state.user.role === 'editor'
          ? [
              { id: 'filter', label: '档期认领' },
              { id: 'quick', label: '快录' },
              { id: 'me', label: '我的' }
            ]
          : [
              { id: 'filter', label: '档期认领' },
              { id: 'me', label: '我的' }
            ]);

    return `
      <div class="tabbar">
        <div class="tabbar-inner">
          ${tabs.map((t) => `<button class="tab-btn ${state.activeTab === t.id ? 'active' : ''}" data-gotab="${t.id}">${t.label}${t.badge ? `<span class="tab-badge">${t.badge > 99 ? '99+' : t.badge}</span>` : ''}</button>`).join('')}
        </div>
      </div>
    `;
  }

  function render() {
    const root = document.getElementById('root');
    if (state.booting && !state.user) {
      root.innerHTML = `
        <div class="auth-wrap" style="text-align:center;margin-top:90px;">
          <div class="auth-logo">
            <img src="/images/logo.png" alt="橙月" />
            <h1>橙月 · 档期管理</h1>
            <p>正在自动登录…</p>
          </div>
        </div>
      `;
      return;
    }
    if (!state.token || !state.user) {
      root.innerHTML = renderAuth();
      bindEvents();
      return;
    }
    if (!['admin', 'editor', 'viewer'].includes(state.user.role)) {
      root.innerHTML = renderPendingWall();
      bindEvents();
      return;
    }

    let body = '';
    if (state.activeTab === 'overview') body = renderOverview();
    else if (state.activeTab === 'quick') body = renderQuickAdd();
    else if (state.activeTab === 'staff') body = renderStaff();
    else if (state.activeTab === 'filter') body = renderFilter();
    else if (state.activeTab === 'anomaly') body = renderAnomaly();
    else if (state.activeTab === 'admin') body = renderAdmin();
    else if (state.activeTab === 'me') body = renderMe();

    root.innerHTML = `
      <div class="app-shell">
        ${renderTopbar()}
        <div class="main">${body}</div>
      </div>
      ${renderTabbar()}
      ${renderEditOrderModal()}
      ${renderEditUserModal()}
      ${renderAiChatModal()}
    `;
    bindEvents();
  }

  function bindEvents() {
    const $ = (id) => document.getElementById(id);

    // Auth
    document.querySelectorAll('[data-authmode]').forEach((el) => {
      el.onclick = () => { state.authMode = el.dataset.authmode; render(); };
    });
    document.querySelectorAll('[data-regjob]').forEach((el) => {
      el.onclick = () => {
        document.querySelectorAll('[data-regjob]').forEach((b) => b.classList.remove('active'));
        el.classList.add('active');
        if ($('regJob')) $('regJob').value = el.dataset.regjob;
      };
    });

    if ($('authRemember')) {
      $('authRemember').onchange = (e) => { state.rememberMe = !!e.target.checked; };
    }

    if ($('btnSetupAdmin')) {
      $('btnSetupAdmin').onclick = async () => {
        try {
          const name = $('authName').value.trim();
          const res = await api('/api/auth/setupAdmin', { name, password: $('authPwd').value });
          if (!res.ok) return showToast(res.error);
          state.initialized = true;
          saveAuthToken(res.token, true, name);
          await refreshProfile(true);
        } catch (e) { showToast(e.message); }
      };
    }

    if ($('btnLogin')) {
      $('btnLogin').onclick = async () => {
        try {
          const name = $('authName').value.trim();
          const remember = $('authRemember') ? !!$('authRemember').checked : true;
          state.rememberMe = remember;
          const res = await api('/api/auth/login', { name, password: $('authPwd').value, remember });
          if (!res.ok) return showToast(res.error);
          saveAuthToken(res.token, remember, name);
          await refreshProfile(true);
        } catch (e) { showToast(e.message); }
      };
    }

    if ($('btnRegister')) {
      $('btnRegister').onclick = async () => {
        try {
          const name = $('authName').value.trim();
          const res = await api('/api/auth/register', {
            name,
            jobTitle: $('regJob').value,
            password: $('authPwd').value
          });
          if (!res.ok) return showToast(res.error);
          saveAuthToken(res.token, true, name);
          showToast('申请已提交');
          await refreshProfile(false);
        } catch (e) { showToast(e.message); }
      };
    }

    if ($('btnRecheck')) $('btnRecheck').onclick = () => refreshProfile(true);
    if ($('btnLogout')) {
      $('btnLogout').onclick = async () => {
        await api('/api/auth/logout', {}).catch(() => {});
        clearAuthToken();
        state.workbook = null;
        localStorage.removeItem('om_wb_cache');
        render();
      };
    }

    if ($('btnSync')) $('btnSync').onclick = () => syncDocs(true, false);
    if ($('btnJumpUnpaid')) {
      $('btnJumpUnpaid').onclick = () => {
        state.filter.sheetName = '全部';
        state.filter.day = null;
        state.filter.balanceFilter = 'unpaid';
        state.filter.onlyAnomaly = false;
        state.activeTab = 'filter';
        render();
      };
    }
    if ($('btnToggleAnomaly')) {
      $('btnToggleAnomaly').onclick = () => {
        state.filter.onlyAnomaly = !state.filter.onlyAnomaly;
        render();
      };
    }
    if ($('btnCycleTheme')) {
      $('btnCycleTheme').onclick = () => {
        const next = state.theme === 'system' ? 'light' : (state.theme === 'light' ? 'dark' : 'system');
        applyTheme(next);
        render();
      };
    }
    document.querySelectorAll('[data-settheme]').forEach((el) => {
      el.onclick = () => { applyTheme(el.dataset.settheme); render(); };
    });

    document.querySelectorAll('[data-gotab]').forEach((el) => {
      el.onclick = () => { state.activeTab = el.dataset.gotab; render(); };
    });

    if ($('btnCopyReport') && state.workbook) {
      $('btnCopyReport').onclick = () => copyText(A.buildOverviewReport(state.workbook), '汇总已复制');
    }

    // Quick Add
    const syncQuickFields = () => {
      if ($('qRaw')) state.quick.rawText = $('qRaw').value;
      if ($('qSheet')) state.quick.targetSheetName = $('qSheet').value;
      if ($('qCustomer')) state.quick.customerName = $('qCustomer').value;
      if ($('qContact')) state.quick.contact = $('qContact').value;
      if ($('qDay')) state.quick.appointmentDay = $('qDay').value;
      if ($('qTime')) state.quick.appointmentTime = $('qTime').value;
      if ($('qStatus')) state.quick.balanceStatus = $('qStatus').value;
      if ($('qDeposit')) state.quick.deposit = $('qDeposit').value;
      if ($('qBalance')) state.quick.balance = $('qBalance').value;
      if ($('qTotal')) state.quick.totalAmount = $('qTotal').value;
      if ($('qPg')) state.quick.photographer = $('qPg').value;
      if ($('qMk')) state.quick.makeupArtist = $('qMk').value;
      if ($('qPreRemark')) state.quick.preRemark = $('qPreRemark').value;
    };

    const autoCalcTotal = () => {
      const d = parseFloat($('qDeposit').value || '0') || 0;
      const b = parseFloat($('qBalance').value || '0') || 0;
      if (d > 0 || b > 0) {
        const sum = Math.round((d + b) * 100) / 100;
        $('qTotal').value = String(sum);
        state.quick.totalAmount = String(sum);
      }
    };
    if ($('qDeposit')) $('qDeposit').oninput = () => { syncQuickFields(); autoCalcTotal(); };
    if ($('qBalance')) $('qBalance').oninput = () => { syncQuickFields(); autoCalcTotal(); };

    const doParseQuick = (txt, silent) => {
      const parsed = SP.parseFuzzyBooking(txt, getKnownStaff('photographer'), getKnownStaff('makeupArtist'));
      Object.assign(state.quick, {
        rawText: txt,
        targetSheetName: parsed.targetSheetName || state.quick.targetSheetName,
        customerName: parsed.customerName || '',
        contact: parsed.contact || '',
        appointmentDay: parsed.appointmentDay || '',
        appointmentTime: parsed.appointmentTime || '',
        deposit: parsed.deposit || '',
        balance: parsed.balance || '',
        totalAmount: parsed.totalAmount || '',
        photographer: parsed.photographer || '',
        makeupArtist: parsed.makeupArtist || '',
        preRemark: parsed.preRemark || ''
      });
      if (!silent) {
        render();
        showToast('已解析填充，请核对');
      } else {
        if ($('qSheet')) $('qSheet').value = state.quick.targetSheetName;
        if ($('qCustomer')) $('qCustomer').value = state.quick.customerName;
        if ($('qContact')) $('qContact').value = state.quick.contact;
        if ($('qDay')) $('qDay').value = state.quick.appointmentDay;
        if ($('qTime')) $('qTime').value = state.quick.appointmentTime;
        if ($('qDeposit')) $('qDeposit').value = state.quick.deposit;
        if ($('qBalance')) $('qBalance').value = state.quick.balance;
        if ($('qTotal')) $('qTotal').value = state.quick.totalAmount;
        if ($('qPg')) $('qPg').value = state.quick.photographer;
        if ($('qMk')) $('qMk').value = state.quick.makeupArtist;
        if ($('qPreRemark')) $('qPreRemark').value = state.quick.preRemark;
      }
    };

    let quickTimer = null;
    if ($('qRaw')) {
      $('qRaw').oninput = () => {
        const txt = $('qRaw').value;
        state.quick.rawText = txt;
        clearTimeout(quickTimer);
        if (!txt.trim()) return;
        quickTimer = setTimeout(() => doParseQuick(txt, true), 350);
      };
    }
    document.querySelectorAll('[data-sample]').forEach((el) => {
      el.onclick = () => doParseQuick(el.dataset.sample, false);
    });

    if ($('btnParseQuick')) {
      $('btnParseQuick').onclick = () => {
        const txt = ($('qRaw').value || '').trim();
        if (!txt) return showToast('请先输入预约文本');
        doParseQuick(txt);
      };
    }
    if ($('btnPasteParse')) {
      $('btnPasteParse').onclick = async () => {
        try {
          const txt = await navigator.clipboard.readText();
          if (!txt) return showToast('剪贴板为空');
          doParseQuick(txt);
        } catch (_) {
          showToast('请长按输入框手动粘贴');
        }
      };
    }
    if ($('btnClearQuick')) {
      $('btnClearQuick').onclick = () => {
        Object.assign(state.quick, {
          rawText: '', customerName: '', contact: '', appointmentDay: `${TODAY_MONTH}月${TODAY_DAY}日`,
          appointmentTime: '', deposit: '', balance: '', totalAmount: '',
          makeupArtist: '', photographer: '', preRemark: '', balanceStatus: '未结清'
        });
        render();
      };
    }
    document.querySelectorAll('[data-pickpg]').forEach((el) => {
      el.onclick = () => {
        syncQuickFields();
        const cur = A.splitStaffNames(state.quick.photographer);
        if (!cur.includes(el.dataset.pickpg)) cur.push(el.dataset.pickpg);
        state.quick.photographer = cur.join('/');
        render();
      };
    });
    document.querySelectorAll('[data-pickmk]').forEach((el) => {
      el.onclick = () => {
        syncQuickFields();
        const cur = A.splitStaffNames(state.quick.makeupArtist);
        if (!cur.includes(el.dataset.pickmk)) cur.push(el.dataset.pickmk);
        state.quick.makeupArtist = cur.join('/');
        render();
      };
    });
    if ($('btnSubmitQuick')) {
      $('btnSubmitQuick').onclick = async () => {
        syncQuickFields();
        if (!state.quick.customerName.trim()) return showToast('请填写客人姓名');
        try {
          const res = await callAction('appendBooking', { draft: state.quick });
          showToast(`已写入 ${res.sheetTitle} 第 ${res.rowNumber} 行`);
          await syncDocs();
        } catch (e) { showToast(e.message); }
      };
    }

    // Staff tab
    document.querySelectorAll('[data-staffrole]').forEach((el) => {
      el.onclick = () => { state.staffTabRole = el.dataset.staffrole; render(); };
    });

    // Filter tab
    document.querySelectorAll('[data-fmonth]').forEach((el) => {
      el.onclick = () => {
        const m = el.dataset.fmonth;
        state.filter.sheetName = m;
        if (m !== '全部') {
          state.filter.calMonth = parseInt(m, 10) || TODAY_MONTH;
        }
        state.filter.day = null;
        render();
      };
    });
    if ($('btnToggleCal')) $('btnToggleCal').onclick = () => { state.filter.showCalendar = !state.filter.showCalendar; render(); };
    if ($('btnJumpToday')) $('btnJumpToday').onclick = () => {
      state.filter.sheetName = `${TODAY_MONTH}月`;
      state.filter.calMonth = TODAY_MONTH;
      state.filter.day = TODAY_DAY;
      render();
    };
    if ($('btnClearDay')) $('btnClearDay').onclick = () => { state.filter.day = null; render(); };
    if ($('btnCalToday')) $('btnCalToday').onclick = () => {
      state.filter.sheetName = `${TODAY_MONTH}月`;
      state.filter.calMonth = TODAY_MONTH;
      state.filter.day = TODAY_DAY;
      state.filter.showCalendar = false;
      render();
    };
    if ($('btnCalAll')) $('btnCalAll').onclick = () => {
      state.filter.day = null;
      state.filter.showCalendar = false;
      render();
    };
    document.querySelectorAll('[data-calday]').forEach((el) => {
      el.onclick = () => {
        state.filter.sheetName = `${state.filter.calMonth}月`;
        state.filter.day = Number(el.dataset.calday);
        state.filter.showCalendar = false;
        render();
      };
    });
    if ($('fCustomer')) {
      $('fCustomer').oninput = (e) => {
        state.filter.customerQuery = e.target.value;
        render();
        const inp = document.getElementById('fCustomer');
        if (inp) { inp.focus(); inp.setSelectionRange(inp.value.length, inp.value.length); }
      };
    }
    document.querySelectorAll('[data-fstaff]').forEach((el) => {
      el.onclick = () => { state.filter.staffName = el.dataset.fstaff; render(); };
    });
    document.querySelectorAll('[data-fbal]').forEach((el) => {
      el.onclick = () => { state.filter.balanceFilter = el.dataset.fbal; render(); };
    });
    if ($('btnCopySchedule')) {
      $('btnCopySchedule').onclick = () => {
        const list = getFilteredRecords();
        if (!list.length) return showToast('当前列表为空');
        const title = state.filter.day !== null ? `${state.filter.sheetName}${state.filter.day}日` : state.filter.sheetName;
        const lines = [`【橙月 ${title} 排班名单（${list.length}单）】`];
        list.forEach((r, i) => {
          lines.push(`${i + 1}. ${r.appointmentTime || '待定'} ${r.customerName} | 摄:${r.photographer || '-'} 妆:${r.makeupArtist || '-'}${r.combinedRemarks ? ` | ${r.combinedRemarks}` : ''}`);
        });
        copyText(lines.join('\n'), '排班名单已复制');
      };
    }

    // Order actions
    document.querySelectorAll('[data-expand]').forEach((el) => {
      el.onclick = () => {
        const id = el.dataset.expand;
        state.expandedIds[id] = !state.expandedIds[id];
        render();
      };
    });
    document.querySelectorAll('[data-copy]').forEach((el) => {
      el.onclick = () => copyText(el.dataset.copy, '联系方式已复制');
    });
    document.querySelectorAll('[data-togglebal]').forEach((el) => {
      el.onclick = async () => {
        const rec = (state.workbook.records || []).find((x) => x.id === el.dataset.togglebal);
        if (!rec) return;
        const nextStatus = rec.isBalancePaid ? '未结清' : '已结清';
        try {
          await callAction('updateBalanceStatus', { sheetName: rec.sheetName, rowNumber: rec.rowNumber, balanceStatus: nextStatus });
          showToast(`已更新为${nextStatus}`);
          await syncDocs();
        } catch (e) { showToast(e.message); }
      };
    });
    document.querySelectorAll('[data-claim]').forEach((el) => {
      el.onclick = async () => {
        const rec = (state.workbook.records || []).find((x) => x.id === el.dataset.claim);
        if (!rec) return;
        try {
          await callAction('submitClaim', {
            sheetName: rec.sheetName,
            rowNumber: rec.rowNumber,
            customerName: rec.customerName,
            appointmentDay: rec.appointmentDay,
            staffRole: el.dataset.claimrole
          });
          showToast('认领已上报，等待管理员确认');
          await loadMyClaims();
        } catch (e) { showToast(e.message); }
      };
    });
    document.querySelectorAll('[data-editorder]').forEach((el) => {
      el.onclick = () => {
        const rec = (state.workbook.records || []).find((x) => x.id === el.dataset.editorder);
        if (rec) {
          state.editingRecord = Object.assign({ targetSheetName: rec.sheetName }, rec);
          render();
        }
      };
    });

    // Admin actions
    if ($('btnRefreshAdmin')) $('btnRefreshAdmin').onclick = async () => { await loadAdminData(); render(); showToast('已刷新'); };
    if ($('btnRefreshMyClaims')) $('btnRefreshMyClaims').onclick = async () => { await loadMyClaims(); render(); showToast('已刷新'); };

    if ($('btnApproveAll')) {
      $('btnApproveAll').onclick = async () => {
        try {
          const res = await callAction('adminApproveAllPendingClaims');
          showToast(`已批量确认并写入 ${res.approvedCount} 条`);
          await loadAdminData();
          await syncDocs();
        } catch (e) { showToast(e.message); }
      };
    }
    document.querySelectorAll('[data-revclaim]').forEach((el) => {
      el.onclick = async () => {
        try {
          await callAction('adminReviewClaim', { claimId: el.dataset.revclaim, approve: el.dataset.approve === '1' });
          showToast(el.dataset.approve === '1' ? '已确认并写入文档' : '已驳回');
          await loadAdminData();
          if (el.dataset.approve === '1') await syncDocs();
          else render();
        } catch (e) { showToast(e.message); }
      };
    });
    document.querySelectorAll('[data-seljob]').forEach((el) => {
      el.onchange = async () => {
        try {
          await callAction('adminUpdateUserRole', { userId: el.dataset.seljob, jobTitle: el.value });
          showToast(`职位已设为 ${el.value}`);
          await loadAdminData();
          render();
        } catch (e) { showToast(e.message); }
      };
    });
    document.querySelectorAll('[data-selrole]').forEach((el) => {
      el.onchange = async () => {
        if (el.value === 'pending') return;
        try {
          await callAction('adminUpdateUserRole', { userId: el.dataset.selrole, role: el.value });
          showToast('权限已更新');
          await loadAdminData();
          render();
        } catch (e) { showToast(e.message); await loadAdminData(); render(); }
      };
    });
    document.querySelectorAll('[data-edituser]').forEach((el) => {
      el.onclick = () => {
        const u = state.adminUsers.find((x) => x._id === el.dataset.edituser);
        if (u) { state.editingUser = u; render(); }
      };
    });
    if ($('btnSaveConfig')) {
      $('btnSaveConfig').onclick = async () => {
        const config = {
          displayTitle: $('cfgTitle').value,
          documentInput: $('cfgLink').value,
          clientId: $('cfgClientId').value,
          openId: $('cfgOpenId').value,
          accessToken: $('cfgToken').value,
          clientSecret: $('cfgSecret').value,
          refreshToken: $('cfgRefresh').value
        };
        try {
          await callAction('adminSaveConfig', { config });
          state.adminConfig = config;
          state.hasCloudConfig = true;
          showToast('绑定成功，开始同步…');
          await syncDocs();
        } catch (e) { showToast(e.message); }
      };
    }

    // Modals
    if ($('btnCloseModal')) {
      $('btnCloseModal').onclick = () => { state.editingRecord = null; state.editingUser = null; render(); };
    }
    if ($('modalMask')) {
      $('modalMask').onclick = (e) => {
        if (e.target.id === 'modalMask') { state.editingRecord = null; state.editingUser = null; render(); }
      };
    }
    if ($('btnSaveOrder')) {
      $('btnSaveOrder').onclick = async () => {
        const r = state.editingRecord;
        const payload = {
          sheetName: r.sheetName,
          targetSheetName: $('edTargetSheet').value,
          rowNumber: r.rowNumber,
          serialNo: r.serialNo,
          customerName: $('edCustomer').value,
          contact: $('edContact').value,
          appointmentDay: $('edDay').value,
          appointmentTime: $('edTime').value,
          deposit: $('edDeposit').value,
          balance: $('edBalance').value,
          totalAmount: $('edTotal').value,
          photographer: $('edPg').value,
          makeupArtist: $('edMk').value,
          preRemark: $('edRemark').value,
          postRemark: r.postRemark || '',
          balanceStatus: $('edStatus').value
        };
        try {
          await callAction('updateBooking', { record: payload });
          state.editingRecord = null;
          showToast('已更新并同步文档');
          await syncDocs();
        } catch (e) { showToast(e.message); }
      };
    }
    if ($('btnCancelOrder')) {
      $('btnCancelOrder').onclick = async () => {
        if (!confirm('确认退单并清空腾讯文档中的这一行吗？')) return;
        const r = state.editingRecord;
        try {
          await callAction('updateBooking', { record: { sheetName: r.sheetName, rowNumber: r.rowNumber }, cancelOrder: true });
          state.editingRecord = null;
          showToast('已清空该订单行');
          await syncDocs();
        } catch (e) { showToast(e.message); }
      };
    }
    if ($('btnSaveUser')) {
      $('btnSaveUser').onclick = async () => {
        const u = state.editingUser;
        try {
          await callAction('adminUpdateUserRole', {
            userId: u._id,
            name: $('euName').value,
            jobTitle: $('euJob').value,
            newPassword: $('euPwd').value
          });
          state.editingUser = null;
          showToast('成员资料已更新');
          await loadAdminData();
          render();
        } catch (e) { showToast(e.message); }
      };
    }

    // ========== AI 大模型配置与交互 ==========
    const AI_PRESETS = {
      deepseek: { baseUrl: 'https://api.deepseek.com/v1', model: 'deepseek-chat' },
      zhipu: { baseUrl: 'https://open.bigmodel.cn/api/paas/v4', model: 'glm-4-flash' },
      qwen: { baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1', model: 'qwen-plus' },
      moonshot: { baseUrl: 'https://api.moonshot.cn/v1', model: 'moonshot-v1-8k' },
      custom: { baseUrl: '', model: '' }
    };
    document.querySelectorAll('[data-aipreset]').forEach((el) => {
      el.onclick = () => {
        const p = el.dataset.aipreset;
        state.aiConfig.provider = p;
        if (AI_PRESETS[p] && p !== 'custom') {
          state.aiConfig.baseUrl = AI_PRESETS[p].baseUrl;
          state.aiConfig.model = AI_PRESETS[p].model;
        }
        if ($('aiKey')) state.aiConfig.apiKey = $('aiKey').value;
        render();
      };
    });
    if ($('btnSaveAiConfig')) {
      $('btnSaveAiConfig').onclick = async () => {
        const aiConfig = {
          provider: state.aiConfig.provider || 'deepseek',
          baseUrl: ($('aiBaseUrl').value || '').trim(),
          model: ($('aiModel').value || '').trim(),
          apiKey: ($('aiKey').value || '').trim()
        };
        try {
          await callAction('adminSaveAiConfig', { aiConfig });
          state.aiConfig = aiConfig;
          state.hasAiConfig = !!aiConfig.apiKey;
          showToast('AI 大模型配置已保存');
          render();
        } catch (e) { showToast(e.message); }
      };
    }
    if ($('btnTestAiConfig')) {
      $('btnTestAiConfig').onclick = async () => {
        const aiConfig = {
          provider: state.aiConfig.provider || 'deepseek',
          baseUrl: ($('aiBaseUrl').value || '').trim(),
          model: ($('aiModel').value || '').trim(),
          apiKey: ($('aiKey').value || '').trim()
        };
        showToast('正在测试大模型连接…');
        try {
          const res = await callAction('adminTestAiConfig', { aiConfig });
          showToast(`连接成功：${(res.reply || 'OK').slice(0, 20)}`);
        } catch (e) { showToast(e.message); }
      };
    }

    // AI 深度快录 & 批量拆单
    if ($('btnAiParseQuick')) {
      $('btnAiParseQuick').onclick = async () => {
        const txt = ($('qRaw').value || '').trim();
        if (!txt) return showToast('请先粘贴预约聊天记录');
        state.quick.rawText = txt;
        state.aiParsing = true;
        render();
        try {
          const res = await callAction('aiParseBooking', {
            rawText: txt,
            knownPhotographers: getKnownStaff('photographer'),
            knownMakeupArtists: getKnownStaff('makeupArtist')
          });
          const items = res.items || [];
          if (!items.length) {
            showToast('未识别出有效订单，请补充信息');
          } else if (items.length === 1) {
            state.aiBatchItems = [];
            Object.assign(state.quick, items[0], { rawText: txt });
            showToast('AI 已精准填充，请核对后写入');
          } else {
            state.aiBatchItems = items;
            Object.assign(state.quick, items[0], { rawText: txt });
            showToast(`AI 识别到 ${items.length} 条订单，可一键批量写入`);
          }
        } catch (e) {
          showToast(e.message);
        } finally {
          state.aiParsing = false;
          render();
        }
      };
    }
    document.querySelectorAll('[data-batchfill]').forEach((el) => {
      el.onclick = () => {
        const it = state.aiBatchItems[Number(el.dataset.batchfill)];
        if (it) {
          Object.assign(state.quick, it);
          showToast(`已填入「${it.customerName || '该订单'}」到下方表单`);
          render();
        }
      };
    });
    if ($('btnBatchClear')) {
      $('btnBatchClear').onclick = () => { state.aiBatchItems = []; render(); };
    }
    if ($('btnBatchWriteAll')) {
      $('btnBatchWriteAll').onclick = async () => {
        const items = [...state.aiBatchItems];
        if (!items.length) return;
        let okCount = 0;
        showToast(`正在批量写入 ${items.length} 条订单…`);
        try {
          for (const draft of items) {
            await callAction('appendBooking', { draft });
            okCount += 1;
          }
          state.aiBatchItems = [];
          showToast(`已成功批量写入 ${okCount} 条订单！`);
          await syncDocs(true, true);
        } catch (e) {
          showToast(`已写入 ${okCount} 条，后续失败：${e.message}`);
          await syncDocs(true, true);
        }
      };
    }

    // AI 助理弹窗
    if ($('btnOpenAi')) {
      $('btnOpenAi').onclick = () => { state.aiModalOpen = true; render(); };
    }
    if ($('btnCloseAiModal')) {
      $('btnCloseAiModal').onclick = () => { state.aiModalOpen = false; render(); };
    }
    if ($('aiModalMask')) {
      $('aiModalMask').onclick = (e) => {
        if (e.target.id === 'aiModalMask') { state.aiModalOpen = false; render(); }
      };
    }
    if ($('btnClearAiChat')) {
      $('btnClearAiChat').onclick = () => { state.aiMessages = []; render(); };
    }
    const sendAiQuestion = async (qText) => {
      const q = String(qText || '').trim();
      if (!q || state.aiSending) return;
      state.aiMessages.push({ role: 'user', content: q });
      state.aiSending = true;
      render();
      const scrollChat = () => {
        const box = document.getElementById('aiChatList');
        if (box) box.scrollTop = box.scrollHeight;
      };
      scrollChat();
      try {
        const res = await callAction('aiChat', {
          question: q,
          history: state.aiMessages.slice(0, -1).slice(-6),
          records: (state.workbook && state.workbook.records) || []
        });
        state.aiMessages.push({ role: 'assistant', content: res.reply });
      } catch (e) {
        state.aiMessages.push({ role: 'assistant', content: `出错了：${e.message}` });
      } finally {
        state.aiSending = false;
        render();
        scrollChat();
      }
    };
    if ($('btnSendAiChat')) {
      $('btnSendAiChat').onclick = () => sendAiQuestion($('aiQuestionInput').value);
    }
    if ($('aiQuestionInput')) {
      $('aiQuestionInput').onkeydown = (e) => {
        if (e.key === 'Enter' && !e.shiftKey) {
          e.preventDefault();
          sendAiQuestion($('aiQuestionInput').value);
        }
      };
    }
    document.querySelectorAll('[data-aiprompt]').forEach((el) => {
      el.onclick = () => sendAiQuestion(el.dataset.aiprompt);
    });
    document.querySelectorAll('[data-copyai]').forEach((el) => {
      el.onclick = () => {
        const m = state.aiMessages[Number(el.dataset.copyai)];
        if (m && m.content) copyText(m.content, '已复制 AI 回复');
      };
    });
  }

  initApp();
})();
