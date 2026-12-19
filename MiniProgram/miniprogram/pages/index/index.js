const analyzer = require('../../utils/analyzer');
const { parseFuzzyBooking } = require('../../utils/smartParser');
const aiClient = require('../../utils/aiClient');

const ROLE_LABELS = {
  admin: '管理员',
  editor: '查看 + 编辑',
  viewer: '仅查看',
  pending: '待审核',
  disabled: '已禁用',
  guest: '未授权'
};

const CLAIM_STATUS_LABELS = {
  pending: '待确认',
  approved: '已通过',
  rejected: '已驳回'
};

function formatClock(ts) {
  if (!ts) return '';
  const d = new Date(ts);
  const m = d.getMonth() + 1;
  const day = d.getDate();
  const hh = String(d.getHours()).padStart(2, '0');
  const mm = String(d.getMinutes()).padStart(2, '0');
  return `${m}/${day} ${hh}:${mm}`;
}

function extractDayNumber(dayStr) {
  const s = String(dayStr || '').trim();
  if (!s) return 0;
  // 处理 "1月12日" -> 12, "12日" -> 12, "12" -> 12
  const m1 = s.match(/月\s*(\d{1,2})/);
  if (m1) return parseInt(m1[1], 10);
  const m2 = s.match(/(\d{1,2})/);
  return m2 ? parseInt(m2[1], 10) : 0;
}

function extractMonthNumber(sheetName) {
  const m = String(sheetName || '').match(/(\d{1,2})/);
  return m ? parseInt(m[1], 10) : 99;
}

function parseTimeMinutes(timeStr) {
  const s = String(timeStr || '').trim().replace(/：/g, ':');
  const m = s.match(/(\d{1,2}):(\d{1,2})/);
  if (!m) return 9999; // 未填时间的排在最后
  return parseInt(m[1], 10) * 60 + parseInt(m[2], 10);
}

function buildCalendarCells(year, month, bookedDaysSet, selectedDay, todayYear, todayMonth, todayDay) {
  const firstWeekday = new Date(year, month - 1, 1).getDay(); // 0=日..6=六
  const daysInMonth = new Date(year, month, 0).getDate();
  const cells = [];
  for (let i = 0; i < firstWeekday; i++) {
    cells.push({ empty: true, key: `e-${i}` });
  }
  for (let d = 1; d <= daysInMonth; d++) {
    cells.push({
      empty: false,
      key: `d-${d}`,
      day: d,
      hasBooking: bookedDaysSet.has(d),
      isSelected: selectedDay === d,
      isToday: year === todayYear && month === todayMonth && d === todayDay
    });
  }
  return cells;
}

Page({
  data: {
    loading: true,
    syncing: false,
    writing: false,
    user: { role: 'guest', name: '', jobTitle: '', openid: '' },
    roleLabel: '',
    canEdit: false,
    isAdmin: false,
    hasCloudConfig: false,
    hasAiConfig: false,
    aiAvailableForMe: false,

    // AI 配置与交互状态
    showAdminAiConfig: false,
    adminAiConfig: {
      provider: 'deepseek',
      baseUrl: 'https://api.deepseek.com/v1',
      apiKey: '',
      model: 'deepseek-chat',
      allowStaff: false
    },
    aiParsing: false,
    aiImageParsing: false,
    quickImagePreview: '',
    aiBatchItems: [],
    aiModalOpen: false,
    aiSending: false,
    aiInput: '',
    aiMessages: [],
    aiQuickPrompts: [],

    // 游客申请表单（固定选择职位 + 手动输入姓名）
    jobOptions: ['化妆师', '摄影师', '客服'],
    applyJobTitle: '摄影师',
    applyName: '',

    // 管理员 Tab: overview | quick | staff | filter | anomaly | admin
    // 非管理员 Tab: filter(档期/认领) | quick(仅editor) | mine(我的)
    tab: 'overview',

    // 表格数据与统计（统计汇总仅管理员可见）
    fileName: '橙月档期',
    sheetNames: ['1月', '2月', '3月', '4月', '5月', '6月', '7月', '8月', '9月', '10月', '11月', '12月'],
    totalSummary: { orderCount: 0, depositText: '0', balanceText: '0', revenueText: '0' },
    monthlyStats: [],
    anomalyCount: 0,

    // 已登录注册的员工名录（自动并入筛选栏）
    registeredStaff: { photographers: [], makeupArtists: [], customerServices: [] },

    // 展开某条订单的详情 ID
    expandedId: '',

    // 人员页（仅管理员）
    staffRole: 'photographer',
    staffMonth: '',
    staffList: [],

    // 筛选 / 档期页（默认显示系统当天，按预约时间升序排列）
    calendarExpanded: false,
    calendarYear: new Date().getFullYear(),
    calendarMonth: new Date().getMonth() + 1,
    calendarCells: [],
    filterDay: new Date().getDate(), // 0 表示不限日期
    filterDateLabel: `${new Date().getMonth() + 1}月${new Date().getDate()}日（今天）`,

    filterSheetIndex: 0,
    filterSheetOptions: ['全部月份'],
    filterStaffType: 'all', // all | photographer | makeupArtist
    filterStaffName: '',    // 空字符串表示全部员工；'__UNASSIGNED__' 表示未分配
    filterStaffChips: [],   // [{ key, type, name, label }]
    filterCustomerName: '', // 客人姓名手动输入
    filterOnlyUnpaid: false,
    filterOnlyAnomaly: false,
    filteredSummary: { orderCount: 0, depositText: '0', balanceText: '0', revenueText: '0' },
    filteredList: [],

    // 异常页（仅管理员）
    anomalyTypes: ['全部', '未付尾款', '金额不平', '未分配摄影师', '未分配化妆师', '信息缺失'],
    selectedAnomalyType: '全部',
    anomalyList: [],

    // 员工「我的」页
    myServiceRecords: [],
    myClaims: [],

    // 快录页（含撞档提醒与快捷员工名单）
    quickRaw: '',
    quickSheetIndex: 0,
    quickPhotoOptions: [],
    quickMakeupOptions: [],
    quickConflictWarning: '',
    quick: {
      targetSheetName: '1月',
      customerName: '',
      contact: '',
      appointmentDay: '',
      appointmentTime: '',
      deposit: '',
      balance: '',
      totalAmount: '',
      photographer: '',
      makeupArtist: '',
      preRemark: '',
      postRemark: '',
      balanceStatus: '未结清'
    },

    // 管理员编辑订单弹窗（支持跨月改期与退单）
    editingRecord: null,
    editSheetIndex: 0,
    savingEdit: false,

    // 管理员当日确认情况 & 认领审批列表 & 成员管理
    todayClaimStats: { pendingTotal: 0, todaySubmitted: 0, todayApproved: 0, todayRejected: 0 },
    adminClaims: [],
    showAdminConfig: false,
    adminConfig: {
      displayTitle: '2027档期',
      documentInput: '',
      clientId: '',
      clientSecret: '',
      openId: '',
      accessToken: '',
      refreshToken: ''
    },
    adminUsers: []
  },

  workbook: null,

  onLoad() {
    this.initSession();
  },

  onPullDownRefresh() {
    if (['admin', 'editor', 'viewer'].includes(this.data.user.role)) {
      Promise.all([
        this.syncCloudDocs(),
        this.data.isAdmin ? this.loadAdminData() : this.loadMyClaims()
      ]).finally(() => wx.stopPullDownRefresh());
    } else {
      this.initSession().finally(() => wx.stopPullDownRefresh());
    }
  },

  async callApi(action, payload = {}) {
    const res = await wx.cloud.callFunction({
      name: 'scheduleApi',
      data: Object.assign({ action }, payload)
    });
    const result = res.result || {};
    if (!result.ok) {
      throw new Error(result.error || '请求失败');
    }
    return result;
  },

  async initSession() {
    this.setData({ loading: true });
    try {
      const res = await this.callApi('getProfile');
      const user = res.user || { role: 'guest', name: '' };
      const isAuthorized = ['admin', 'editor', 'viewer'].includes(user.role);
      const isAdmin = user.role === 'admin';
      const canEdit = user.role === 'admin' || user.role === 'editor';

      // 非管理员默认进入「档期/认领(filter)」，绝不进入汇总总览页
      let initialTab = isAdmin ? 'overview' : 'filter';
      if (isAdmin && !res.hasCloudConfig) {
        initialTab = 'admin';
      }

      this.setData({
        user,
        roleLabel: user.jobTitle ? `${user.jobTitle} · ${ROLE_LABELS[user.role] || user.role}` : (ROLE_LABELS[user.role] || user.role),
        isAdmin,
        canEdit,
        tab: initialTab,
        hasCloudConfig: !!res.hasCloudConfig,
        hasAiConfig: !!res.hasAiConfig,
        aiAvailableForMe: !!res.aiAvailableForMe,
        aiQuickPrompts: isAdmin
          ? ['汇总今天和明天的全部排班安排', '列出所有未结清尾款的客人及总金额', '生成本月的经营简报和排班建议', '帮我写一段温柔专业的明日拍摄提醒话术']
          : [`查一下我（${user.name || ''}）近期的排班安排`, '汇总今天的全部客人排班表', '帮我写一段拍照前温馨提醒微信话术', '帮我写一段成片修好通知选片的微信话术'],
        fileName: res.displayTitle || '橙月档期',
        todayClaimStats: res.todayClaimStats || this.data.todayClaimStats,
        registeredStaff: res.registeredStaff || { photographers: [], makeupArtists: [], customerServices: [] },
        showAdminConfig: !res.hasCloudConfig,
        loading: false
      });

      if (isAuthorized) {
        if (res.hasCloudConfig) {
          await this.syncCloudDocs();
        }
        if (isAdmin) {
          this.loadAdminData();
        } else {
          this.loadMyClaims();
        }
      }
    } catch (err) {
      this.setData({ loading: false });
      wx.showModal({ title: '初始化失败', content: err.message || '请确认云函数 scheduleApi 已部署', showCancel: false });
    }
  },

  // ========== 游客申请开通 ==========

  selectApplyJob(e) {
    this.setData({ applyJobTitle: e.currentTarget.dataset.job });
  },

  onApplyNameInput(e) {
    this.setData({ applyName: e.detail.value });
  },

  async submitAccessRequest() {
    const name = this.data.applyName.trim();
    const jobTitle = this.data.applyJobTitle;
    if (!name) {
      wx.showToast({ title: '请先填写工作人员姓名', icon: 'none' });
      return;
    }
    wx.showLoading({ title: '提交中...' });
    try {
      await this.callApi('requestAccess', { name, jobTitle });
      wx.hideLoading();
      wx.showToast({ title: '已提交，等待管理员通过', icon: 'success' });
      this.initSession();
    } catch (err) {
      wx.hideLoading();
      wx.showToast({ title: err.message, icon: 'none' });
    }
  },

  // ========== 同步腾讯文档数据 ==========

  async syncCloudDocs() {
    this.setData({ syncing: true });
    try {
      const res = await this.callApi('syncDocs');
      const wb = analyzer.buildWorkbook(res.fileName || '腾讯文档档期表', res.rawSheets || []);
      this.workbook = wb;
      this.refreshComputedViews();
      this.setData({ syncing: false });
      wx.showToast({ title: this.data.isAdmin ? `已同步 ${wb.records.length} 单` : '已同步最新档期', icon: 'success' });
    } catch (err) {
      this.setData({ syncing: false });
      wx.showToast({ title: err.message || '同步失败', icon: 'none', duration: 2600 });
    }
  },

  refreshComputedViews() {
    const wb = this.workbook;
    if (!wb) return;
    const totalSummary = analyzer.summarize(wb.records);
    const monthlyStats = analyzer.monthlyStats(wb);
    const allAnoms = wb.records.filter((r) => r.anomalies.length > 0);

    // 合并表格里的员工 + 所有已登录注册的员工（自动加入筛选栏！）
    const reg = this.data.registeredStaff || { photographers: [], makeupArtists: [] };
    const photos = Array.from(new Set([
      ...analyzer.allStaffNames(wb, 'photographer'),
      ...(reg.photographers || [])
    ])).sort();
    const makeups = Array.from(new Set([
      ...analyzer.allStaffNames(wb, 'makeupArtist'),
      ...(reg.makeupArtists || [])
    ])).sort();

    const staffChips = [
      { key: 'all', type: 'all', name: '', label: '全部员工' }
    ];
    photos.forEach((n) => staffChips.push({ key: `p-${n}`, type: 'photographer', name: n, label: `摄:${n}` }));
    makeups.forEach((n) => staffChips.push({ key: `m-${n}`, type: 'makeupArtist', name: n, label: `妆:${n}` }));
    staffChips.push({ key: 'p-none', type: 'photographer', name: '__UNASSIGNED__', label: '未分摄影' });
    staffChips.push({ key: 'm-none', type: 'makeupArtist', name: '__UNASSIGNED__', label: '未分化妆' });

    const myName = String(this.data.user.name || '').trim();
    const myServiceRecords = myName
      ? wb.records.filter((r) => {
          const ps = analyzer.splitStaffNames(r.photographer);
          const ms = analyzer.splitStaffNames(r.makeupArtist);
          return ps.includes(myName) || ms.includes(myName);
        })
      : [];

    const sheetOptions = ['全部月份', ...wb.sheetNames];
    // 首次同步时默认定位到系统当月+当天
    let sheetIdx = this.data.filterSheetIndex;
    if (!this._hasInitializedTodayFilter) {
      this._hasInitializedTodayFilter = true;
      const now = new Date();
      const todayMonthName = `${now.getMonth() + 1}月`;
      const foundIdx = sheetOptions.indexOf(todayMonthName);
      sheetIdx = foundIdx > 0 ? foundIdx : 0;
    }

    this.setData({
      fileName: wb.fileName,
      sheetNames: wb.sheetNames.length ? wb.sheetNames : this.data.sheetNames,
      totalSummary,
      monthlyStats,
      anomalyCount: allAnoms.length,
      myServiceRecords,
      filterSheetOptions: sheetOptions,
      filterSheetIndex: sheetIdx,
      filterStaffChips: staffChips,
      quickPhotoOptions: photos,
      quickMakeupOptions: makeups
    }, () => {
      if (this.data.isAdmin) {
        this.updateStaffView();
        this.updateAnomalyView();
      }
      this.rebuildCalendarAndFilter();
    });
  },

  // ========== 底部导航与折叠交互 ==========

  switchTab(e) {
    const tab = e.currentTarget.dataset.tab;
    if (!this.data.isAdmin && ['overview', 'staff', 'anomaly', 'admin'].includes(tab)) {
      return;
    }
    if (tab === 'quick' && !this.data.canEdit) {
      wx.showToast({ title: '仅查看权限不可录入', icon: 'none' });
      return;
    }
    this.setData({ tab, expandedId: '' });
    if (tab === 'admin') {
      this.loadAdminData();
    } else if (tab === 'mine') {
      this.loadMyClaims();
    }
  },

  toggleExpandRecord(e) {
    const id = e.currentTarget.dataset.id;
    this.setData({ expandedId: this.data.expandedId === id ? '' : id });
  },

  toggleCalendar() {
    this.setData({ calendarExpanded: !this.data.calendarExpanded });
  },

  jumpMonthFilter(e) {
    const sheet = e.currentTarget.dataset.sheet;
    const idx = this.data.filterSheetOptions.indexOf(sheet);
    this.setData({
      tab: 'filter',
      filterSheetIndex: idx >= 0 ? idx : 0,
      filterDay: 0, // 从总览点某月进来，看该月全部（不限单日）
      filterStaffType: 'all',
      filterStaffName: '',
      filterCustomerName: '',
      filterOnlyUnpaid: false,
      filterOnlyAnomaly: false
    }, () => this.rebuildCalendarAndFilter());
  },

  selectFilterMonthChip(e) {
    const idx = Number(e.currentTarget.dataset.index);
    const sheetOpt = this.data.filterSheetOptions[idx];
    const now = new Date();
    const mNum = idx > 0 ? extractMonthNumber(sheetOpt) : (now.getMonth() + 1);
    const nextMonth = (mNum >= 1 && mNum <= 12) ? mNum : (now.getMonth() + 1);
    // 切换月份时：若切回系统当月且当前为不限则保留不限；若选全部月份则清掉单日限制
    const nextDay = idx === 0 ? 0 : this.data.filterDay;
    this.setData({
      filterSheetIndex: idx,
      calendarMonth: nextMonth,
      filterDay: nextDay
    }, () => this.rebuildCalendarAndFilter());
  },

  selectCalendarDay(e) {
    const day = Number(e.currentTarget.dataset.day);
    if (!day) return;
    // 若当前在「全部月份」，点日历某天时自动定位到日历对应月份
    let sheetIdx = this.data.filterSheetIndex;
    if (sheetIdx === 0) {
      const targetName = `${this.data.calendarMonth}月`;
      const found = this.data.filterSheetOptions.indexOf(targetName);
      if (found > 0) sheetIdx = found;
    }
    this.setData({
      filterSheetIndex: sheetIdx,
      filterDay: day,
      calendarExpanded: false
    }, () => this.rebuildCalendarAndFilter());
  },

  selectAnyDate() {
    this.setData({ filterDay: 0, calendarExpanded: false }, () => this.rebuildCalendarAndFilter());
  },

  selectTodayDate() {
    const now = new Date();
    const m = now.getMonth() + 1;
    const d = now.getDate();
    const found = this.data.filterSheetOptions.indexOf(`${m}月`);
    this.setData({
      calendarYear: now.getFullYear(),
      calendarMonth: m,
      filterSheetIndex: found > 0 ? found : this.data.filterSheetIndex,
      filterDay: d,
      calendarExpanded: false
    }, () => this.rebuildCalendarAndFilter());
  },

  selectStaffChip(e) {
    const { type, name } = e.currentTarget.dataset;
    this.setData({
      filterStaffType: type || 'all',
      filterStaffName: name || ''
    }, () => this.updateFilterView());
  },

  rebuildCalendarAndFilter() {
    const now = new Date();
    const ty = now.getFullYear();
    const tm = now.getMonth() + 1;
    const td = now.getDate();
    const sheetOpt = this.data.filterSheetOptions[this.data.filterSheetIndex] || '全部月份';
    const calMonth = this.data.filterSheetIndex > 0 ? extractMonthNumber(sheetOpt) : this.data.calendarMonth;
    const safeMonth = (calMonth >= 1 && calMonth <= 12) ? calMonth : tm;

    // 统计当月有客人的日期集合（在日历格子下显示圆点）
    const bookedDays = new Set();
    if (this.workbook) {
      const targetSheetName = `${safeMonth}月`;
      this.workbook.records.forEach((r) => {
        if (r.sheetName === targetSheetName) {
          const dNum = extractDayNumber(r.appointmentDay);
          if (dNum >= 1 && dNum <= 31) bookedDays.add(dNum);
        }
      });
    }

    const fDay = this.data.filterDay;
    const cells = buildCalendarCells(this.data.calendarYear, safeMonth, bookedDays, fDay, ty, tm, td);
    let label = '不限日期';
    if (fDay > 0) {
      const isToday = safeMonth === tm && fDay === td;
      label = `${safeMonth}月${fDay}日${isToday ? '（今天）' : ''}`;
    } else if (this.data.filterSheetIndex > 0) {
      label = `${sheetOpt} · 不限日期`;
    }

    this.setData({
      calendarMonth: safeMonth,
      calendarCells: cells,
      filterDateLabel: label
    }, () => this.updateFilterView());
  },

  copyOverviewReport() {
    if (!this.workbook || !this.data.isAdmin) return;
    const text = analyzer.buildOverviewReport(this.workbook);
    wx.setClipboardData({
      data: text,
      success: () => wx.showToast({ title: '已复制微信汇总报告', icon: 'success' })
    });
  },

  // 一键复制当前排班表（发工作室微信群）
  copyScheduleList() {
    const list = this.data.filteredList || [];
    if (!list.length) {
      wx.showToast({ title: '当前没有可复制的排班', icon: 'none' });
      return;
    }
    const header = `【橙月排班 · ${this.data.filterDateLabel}（共 ${list.length} 单）】`;
    const lines = [header];
    list.forEach((r, idx) => {
      const timePart = [r.appointmentDay, r.appointmentTime].filter(Boolean).join(' ');
      const staff = `摄:${r.photographer || '待定'} 妆:${r.makeupArtist || '待定'}`;
      const status = r.balanceStatus || '未结清';
      const remark = r.combinedRemarks ? ` (${r.combinedRemarks})` : '';
      lines.push(`${idx + 1}. ${timePart} ${r.customerName || '(未填)'} | ${staff} | ${status}${remark}`);
    });
    wx.setClipboardData({
      data: lines.join('\n'),
      success: () => wx.showToast({ title: '已复制排班，可发微信群', icon: 'success' })
    });
  },

  // 联系方式一键拨号（11位手机号）或一键复制（微信号）
  onContactTap(e) {
    const contact = String(e.currentTarget.dataset.contact || '').trim();
    if (!contact) return;
    const phoneMatch = contact.match(/1[3-9]\d{9}/);
    if (phoneMatch) {
      wx.makePhoneCall({ phoneNumber: phoneMatch[0] });
    } else {
      wx.setClipboardData({
        data: contact,
        success: () => wx.showToast({ title: '已复制联系方式', icon: 'success' })
      });
    }
  },

  // ========== 人员页（仅管理员） ==========

  setStaffRole(e) {
    this.setData({ staffRole: e.currentTarget.dataset.role }, () => this.updateStaffView());
  },

  setStaffMonth(e) {
    this.setData({ staffMonth: e.currentTarget.dataset.month || '' }, () => this.updateStaffView());
  },

  updateStaffView() {
    if (!this.workbook) return;
    const list = analyzer.staffStats(this.workbook, this.data.staffRole, this.data.staffMonth || null);
    this.setData({ staffList: list });
  },

  jumpStaffCustomers(e) {
    const name = e.currentTarget.dataset.name;
    const isUnassigned = e.currentTarget.dataset.unassigned;
    const monthOpt = this.data.staffMonth;
    const sheetIdx = monthOpt ? Math.max(0, this.data.filterSheetOptions.indexOf(monthOpt)) : 0;

    this.setData({
      tab: 'filter',
      filterSheetIndex: sheetIdx,
      filterDay: 0,
      filterStaffType: this.data.staffRole,
      filterStaffName: isUnassigned ? '__UNASSIGNED__' : name,
      filterCustomerName: '',
      filterOnlyUnpaid: false,
      filterOnlyAnomaly: false
    }, () => this.rebuildCalendarAndFilter());
  },

  // ========== 筛选 / 档期页 ==========

  onFilterCustomerInput(e) {
    this.setData({ filterCustomerName: e.detail.value }, () => this.updateFilterView());
  },
  onToggleUnpaid(e) {
    this.setData({ filterOnlyUnpaid: e.detail.value }, () => this.updateFilterView());
  },
  onToggleAnomaly(e) {
    this.setData({ filterOnlyAnomaly: e.detail.value }, () => this.updateFilterView());
  },
  resetFilters() {
    this.setData({
      filterSheetIndex: 0,
      filterDay: 0,
      filterStaffType: 'all',
      filterStaffName: '',
      filterCustomerName: '',
      filterOnlyUnpaid: false,
      filterOnlyAnomaly: false
    }, () => this.rebuildCalendarAndFilter());
  },

  updateFilterView() {
    if (!this.workbook) return;
    const sheetOpt = this.data.filterSheetOptions[this.data.filterSheetIndex];
    const fDay = this.data.filterDay;
    const sType = this.data.filterStaffType;
    const sName = this.data.filterStaffName;
    const nameKw = (this.data.filterCustomerName || '').trim().toLowerCase();

    const matched = this.workbook.records.filter((r) => {
      if (this.data.filterSheetIndex > 0 && r.sheetName !== sheetOpt) return false;
      if (fDay > 0) {
        if (extractDayNumber(r.appointmentDay) !== fDay) return false;
      }
      if (sType === 'photographer' && sName) {
        const ps = analyzer.splitStaffNames(r.photographer);
        if (sName === '__UNASSIGNED__' ? ps.length > 0 : !ps.includes(sName)) return false;
      }
      if (sType === 'makeupArtist' && sName) {
        const ms = analyzer.splitStaffNames(r.makeupArtist);
        if (sName === '__UNASSIGNED__' ? ms.length > 0 : !ms.includes(sName)) return false;
      }
      if (nameKw) {
        if (!String(r.customerName || '').toLowerCase().includes(nameKw)) return false;
      }
      if (this.data.filterOnlyUnpaid && !r.anomalies.includes('未付尾款')) return false;
      if (this.data.filterOnlyAnomaly && r.anomalies.length === 0) return false;
      return true;
    });

    // 按月份 -> 日期 -> 预约时间升序排列（当天客人严格按时间先后顺序）
    matched.sort((a, b) => {
      const ma = extractMonthNumber(a.sheetName);
      const mb = extractMonthNumber(b.sheetName);
      if (ma !== mb) return ma - mb;
      const da = extractDayNumber(a.appointmentDay);
      const db = extractDayNumber(b.appointmentDay);
      if (da !== db) return da - db;
      return parseTimeMinutes(a.appointmentTime) - parseTimeMinutes(b.appointmentTime);
    });

    this.setData({
      filteredSummary: analyzer.summarizeForStaff(matched, this.data.filterStaffName, this.data.filterStaffType),
      filteredList: matched.slice(0, 150)
    });
  },

  // ========== 异常页（仅管理员） ==========

  setAnomalyType(e) {
    this.setData({ selectedAnomalyType: e.currentTarget.dataset.type }, () => this.updateAnomalyView());
  },

  updateAnomalyView() {
    if (!this.workbook) return;
    const t = this.data.selectedAnomalyType;
    const list = this.workbook.records.filter((r) => {
      if (!r.anomalies.length) return false;
      return t === '全部' ? true : r.anomalies.includes(t);
    });
    this.setData({ anomalyList: list });
  },

  // ========== 员工服务完成上报认领 ==========

  onClaimOrderTap(e) {
    const id = e.currentTarget.dataset.id;
    const rec = this.workbook && this.workbook.records.find((r) => r.id === id);
    if (!rec) return;
    const staffName = this.data.user.name || '我';
    wx.showActionSheet({
      itemList: [`认领为摄影师（上报：${staffName}）`, `认领为化妆师（上报：${staffName}）`],
      success: async (res) => {
        const staffRole = res.tapIndex === 0 ? 'photographer' : 'makeupArtist';
        wx.showLoading({ title: '上报认领中...' });
        try {
          await this.callApi('submitClaim', {
            sheetName: rec.sheetName,
            rowNumber: rec.rowNumber,
            customerName: rec.customerName,
            appointmentDay: rec.appointmentDay,
            staffRole
          });
          wx.hideLoading();
          wx.showToast({ title: '已上报，待管理员确认', icon: 'success' });
          this.loadMyClaims();
        } catch (err) {
          wx.hideLoading();
          wx.showModal({ title: '上报失败', content: err.message, showCancel: false });
        }
      }
    });
  },

  async loadMyClaims() {
    try {
      const res = await this.callApi('myClaims');
      const list = (res.claims || []).map((c) => Object.assign({}, c, {
        roleText: c.staffRole === 'photographer' ? '摄影师' : '化妆师',
        statusText: CLAIM_STATUS_LABELS[c.status] || c.status,
        timeText: formatClock(c.createdAt)
      }));
      this.setData({ myClaims: list });
    } catch (_) {}
  },

  // ========== 快录页 ==========

  pasteAndParseQuick() {
    wx.getClipboardData({
      success: (res) => {
        const text = String(res.data || '').trim();
        if (!text) {
          wx.showToast({ title: '剪贴板为空', icon: 'none' });
          return;
        }
        this.onQuickRawInput({ detail: { value: text } });
        wx.showToast({ title: '已粘贴并识别', icon: 'success' });
      }
    });
  },

  toggleQuickStaffTag(e) {
    const { field, name } = e.currentTarget.dataset;
    const current = String(this.data.quick[field] || '').trim();
    let arr = current ? analyzer.splitStaffNames(current) : [];
    if (arr.includes(name)) {
      arr = arr.filter((x) => x !== name);
    } else {
      arr.push(name);
    }
    this.setData({ [`quick.${field}`]: arr.join('/') }, () => this.checkQuickConflict());
  },

  checkQuickConflict() {
    if (!this.workbook) return;
    const q = this.data.quick;
    const dayNum = extractDayNumber(q.appointmentDay);
    if (!dayNum) {
      this.setData({ quickConflictWarning: '' });
      return;
    }
    const qTime = parseTimeMinutes(q.appointmentTime);
    const qPhotos = analyzer.splitStaffNames(q.photographer);
    const qMakeups = analyzer.splitStaffNames(q.makeupArtist);
    if (!qPhotos.length && !qMakeups.length) {
      this.setData({ quickConflictWarning: '' });
      return;
    }

    const warnings = [];
    this.workbook.records.forEach((r) => {
      if (r.sheetName !== q.targetSheetName) return;
      if (extractDayNumber(r.appointmentDay) !== dayNum) return;
      const rTime = parseTimeMinutes(r.appointmentTime);
      const closeInTime = qTime === 9999 || rTime === 9999 || Math.abs(qTime - rTime) <= 120;
      if (!closeInTime) return;
      const rPhotos = analyzer.splitStaffNames(r.photographer);
      const rMakeups = analyzer.splitStaffNames(r.makeupArtist);
      qPhotos.forEach((p) => {
        if (rPhotos.includes(p)) warnings.push(`摄影师「${p}」当天 ${r.appointmentTime || ''} 已有「${r.customerName}」`);
      });
      qMakeups.forEach((m) => {
        if (rMakeups.includes(m)) warnings.push(`化妆师「${m}」当天 ${r.appointmentTime || ''} 已有「${r.customerName}」`);
      });
    });
    this.setData({ quickConflictWarning: warnings.slice(0, 2).join('；') });
  },

  onQuickRawInput(e) {
    const val = e.detail.value;
    const wb = this.workbook;
    const parsed = parseFuzzyBooking(
      val,
      this.data.quickPhotoOptions,
      this.data.quickMakeupOptions,
      this.data.sheetNames
    );
    parsed.balanceStatus = '未结清';
    const idx = Math.max(0, this.data.sheetNames.indexOf(parsed.targetSheetName));
    this.setData({ quickRaw: val, quick: parsed, quickSheetIndex: idx }, () => this.checkQuickConflict());
  },

  toggleQuickBalanceStatus() {
    const next = this.data.quick.balanceStatus === '已结清' ? '未结清' : '已结清';
    this.setData({ 'quick.balanceStatus': next });
  },

  useQuickExample(e) {
    this.onQuickRawInput({ detail: { value: e.currentTarget.dataset.text } });
  },

  onQuickSheetChange(e) {
    const idx = Number(e.detail.value);
    this.setData({
      quickSheetIndex: idx,
      'quick.targetSheetName': this.data.sheetNames[idx] || '1月'
    });
  },

  onQuickFieldInput(e) {
    const field = e.currentTarget.dataset.field;
    const val = e.detail.value;
    const patch = { [`quick.${field}`]: val };
    if (field === 'deposit' || field === 'balance') {
      const dep = field === 'deposit' ? val : this.data.quick.deposit;
      const bal = field === 'balance' ? val : this.data.quick.balance;
      const d = Number(dep), b = Number(bal);
      if ((dep !== '' && !isNaN(d)) || (bal !== '' && !isNaN(b))) {
        patch['quick.totalAmount'] = analyzer.fmtMoney((isNaN(d) ? 0 : d) + (isNaN(b) ? 0 : b));
      } else {
        patch['quick.totalAmount'] = '';
      }
    }
    this.setData(patch, () => {
      if (['appointmentDay', 'appointmentTime', 'photographer', 'makeupArtist'].includes(field)) {
        this.checkQuickConflict();
      }
    });
  },

  async submitQuickBooking() {
    if (!this.data.canEdit) return;
    const q = this.data.quick;
    if (!q.customerName && !q.deposit && !q.balance && !q.totalAmount) {
      wx.showToast({ title: '请先输入订单信息', icon: 'none' });
      return;
    }
    this.setData({ writing: true });
    try {
      const res = await this.callApi('appendBooking', { draft: q });
      this.setData({
        writing: false,
        quickRaw: '',
        quick: {
          targetSheetName: q.targetSheetName,
          customerName: '', contact: '', appointmentDay: '', appointmentTime: '',
          deposit: '', balance: '', totalAmount: '', photographer: '', makeupArtist: '', preRemark: '', postRemark: '',
          balanceStatus: '未结清'
        }
      });
      wx.showToast({ title: `已写入${res.sheetTitle}第${res.rowNumber}行`, icon: 'success' });
      this.syncCloudDocs();
    } catch (err) {
      this.setData({ writing: false });
      wx.showModal({ title: '写入失败', content: err.message, showCancel: false });
    }
  },

  // ========== 一键改尾款状态 & 管理员编辑订单 ==========

  async toggleRecordBalanceStatus(e) {
    if (!this.data.canEdit) return;
    const id = e.currentTarget.dataset.id;
    const rec = this.workbook && this.workbook.records.find((r) => r.id === id);
    if (!rec) return;
    const nextStatus = rec.isBalancePaid ? '未结清' : '已结清';

    wx.showLoading({ title: `同步为${nextStatus}...` });
    try {
      await this.callApi('updateBalanceStatus', {
        sheetName: rec.sheetName,
        rowNumber: rec.rowNumber,
        balanceStatus: nextStatus
      });
      wx.hideLoading();
      wx.showToast({ title: `已同步：${nextStatus}`, icon: 'success' });
      await this.syncCloudDocs();
    } catch (err) {
      wx.hideLoading();
      wx.showModal({ title: '同步失败', content: err.message, showCancel: false });
    }
  },

  openEditModal(e) {
    if (!this.data.isAdmin) return;
    const id = e.currentTarget.dataset.id;
    const rec = this.workbook && this.workbook.records.find((r) => r.id === id);
    if (!rec) return;
    const sheetIdx = Math.max(0, this.data.sheetNames.indexOf(rec.sheetName));
    this.setData({
      editSheetIndex: sheetIdx,
      editingRecord: {
        id: rec.id,
        sheetName: rec.sheetName,
        targetSheetName: rec.sheetName,
        rowNumber: rec.rowNumber,
        serialNo: rec.serialNo,
        customerName: rec.customerName,
        contact: rec.contact,
        appointmentDay: rec.appointmentDay,
        appointmentTime: rec.appointmentTime,
        preRemark: rec.preRemark,
        deposit: rec.hasDepositValue ? analyzer.fmtMoney(rec.deposit) : '',
        balance: rec.hasBalanceValue ? analyzer.fmtMoney(rec.balance) : '',
        totalAmount: rec.hasTotalValue ? analyzer.fmtMoney(rec.totalAmount) : analyzer.fmtMoney(rec.effectiveTotal),
        makeupArtist: rec.makeupArtist,
        photographer: rec.photographer,
        postRemark: rec.postRemark,
        balanceStatus: rec.balanceStatus
      }
    });
  },

  onEditSheetChange(e) {
    const idx = Number(e.detail.value);
    this.setData({
      editSheetIndex: idx,
      'editingRecord.targetSheetName': this.data.sheetNames[idx] || this.data.editingRecord.sheetName
    });
  },

  confirmCancelOrder() {
    const rec = this.data.editingRecord;
    if (!rec) return;
    wx.showModal({
      title: '确认退单 / 移除？',
      content: `将清空「${rec.sheetName} 第${rec.rowNumber}行 ${rec.customerName}」的表格记录，确定继续吗？`,
      confirmColor: '#dc2626',
      success: async (res) => {
        if (!res.confirm) return;
        this.setData({ savingEdit: true });
        try {
          await this.callApi('updateBooking', { record: rec, cancelOrder: true });
          this.setData({ savingEdit: false, editingRecord: null });
          wx.showToast({ title: '已退单并清空该行', icon: 'success' });
          await this.syncCloudDocs();
        } catch (err) {
          this.setData({ savingEdit: false });
          wx.showModal({ title: '操作失败', content: err.message, showCancel: false });
        }
      }
    });
  },

  closeEditModal() {
    this.setData({ editingRecord: null });
  },

  noop() {},

  onEditFieldInput(e) {
    const field = e.currentTarget.dataset.field;
    const val = e.detail.value;
    const patch = { [`editingRecord.${field}`]: val };
    if (field === 'deposit' || field === 'balance') {
      const dep = field === 'deposit' ? val : this.data.editingRecord.deposit;
      const bal = field === 'balance' ? val : this.data.editingRecord.balance;
      const d = Number(dep), b = Number(bal);
      if ((dep !== '' && !isNaN(d)) || (bal !== '' && !isNaN(b))) {
        patch['editingRecord.totalAmount'] = analyzer.fmtMoney((isNaN(d) ? 0 : d) + (isNaN(b) ? 0 : b));
      }
    }
    this.setData(patch, () => {
      if (['appointmentDay', 'appointmentTime', 'photographer', 'makeupArtist'].includes(field)) {
        this.checkQuickConflict();
      }
    });
  },

  toggleEditBalanceStatus() {
    if (!this.data.editingRecord) return;
    const next = this.data.editingRecord.balanceStatus === '已结清' ? '未结清' : '已结清';
    this.setData({ 'editingRecord.balanceStatus': next });
  },

  async saveEditedRecord() {
    const rec = this.data.editingRecord;
    if (!rec) return;
    this.setData({ savingEdit: true });
    try {
      await this.callApi('updateBooking', { record: rec });
      this.setData({ savingEdit: false, editingRecord: null });
      wx.showToast({ title: '已同步更新到腾讯文档', icon: 'success' });
      await this.syncCloudDocs();
    } catch (err) {
      this.setData({ savingEdit: false });
      wx.showModal({ title: '保存失败', content: err.message, showCancel: false });
    }
  },

  // ========== 管理员后台：认领审批 / 成员改名与权限 / 腾讯文档配置 ==========

  toggleAdminConfigBox() {
    this.setData({ showAdminConfig: !this.data.showAdminConfig });
  },

  async loadAdminData() {
    if (!this.data.isAdmin) return;
    try {
      const [cfgRes, aiRes, usersRes, claimsRes] = await Promise.all([
        this.callApi('adminGetConfig'),
        this.callApi('adminGetAiConfig'),
        this.callApi('adminListUsers'),
        this.callApi('adminListClaims')
      ]);
      const myOpenid = (this.data.user && this.data.user.openid) || '';
      const jobOpts = this.data.jobOptions || ['化妆师', '摄影师', '客服'];
      const users = (usersRes.users || []).map((u) => {
        const isSelf = !!(myOpenid && u.openid === myOpenid);
        const roleValues = u.role === 'admin' ? ['viewer', 'editor', 'admin'] : ['viewer', 'editor', 'admin', 'disabled'];
        const roleLabels = roleValues.map((rv) => ROLE_LABELS[rv] || rv);
        const rIdx = roleValues.indexOf(u.role);
        const jIdx = jobOpts.indexOf(u.jobTitle);
        return Object.assign({}, u, {
          draftName: u.name || '',
          roleLabel: ROLE_LABELS[u.role] || u.role,
          isSelf,
          jobIndex: jIdx >= 0 ? jIdx : 0,
          roleLabels,
          roleIndex: rIdx >= 0 ? rIdx : 0
        });
      });
      const claims = (claimsRes.claims || []).map((c) => Object.assign({}, c, {
        roleText: c.staffRole === 'photographer' ? '摄影师' : '化妆师',
        statusText: CLAIM_STATUS_LABELS[c.status] || c.status,
        timeText: formatClock(c.createdAt)
      }));
      this.setData({
        adminConfig: cfgRes.config || this.data.adminConfig,
        adminAiConfig: (aiRes && aiRes.aiConfig) || this.data.adminAiConfig,
        adminUsers: users,
        adminClaims: claims,
        todayClaimStats: claimsRes.todayStats || this.data.todayClaimStats
      });
    } catch (err) {
      wx.showToast({ title: err.message, icon: 'none' });
    }
  },

  async approveAllPendingClaims() {
    if (!this.data.todayClaimStats.pendingTotal) return;
    wx.showLoading({ title: '批量写入表格...' });
    try {
      const res = await this.callApi('adminApproveAllPendingClaims');
      wx.hideLoading();
      wx.showToast({ title: `已批量确认 ${res.approvedCount || 0} 条`, icon: 'success' });
      await Promise.all([this.loadAdminData(), this.syncCloudDocs()]);
    } catch (err) {
      wx.hideLoading();
      wx.showModal({ title: '批量确认失败', content: err.message, showCancel: false });
    }
  },

  async reviewClaim(e) {
    const { id, approve } = e.currentTarget.dataset;
    const isApprove = approve === true || approve === 'true';
    wx.showLoading({ title: isApprove ? '写入腾讯文档...' : '处理中...' });
    try {
      await this.callApi('adminReviewClaim', { claimId: id, approve: isApprove });
      wx.hideLoading();
      wx.showToast({ title: isApprove ? '已确认并写入表格' : '已驳回认领', icon: 'success' });
      await Promise.all([this.loadAdminData(), isApprove ? this.syncCloudDocs() : Promise.resolve()]);
    } catch (err) {
      wx.hideLoading();
      wx.showModal({ title: '审批失败', content: err.message, showCancel: false });
    }
  },

  onUserNameDraftInput(e) {
    const idx = Number(e.currentTarget.dataset.index);
    this.setData({ [`adminUsers[${idx}].draftName`]: e.detail.value });
  },

  async saveUserName(e) {
    const idx = Number(e.currentTarget.dataset.index);
    const u = this.data.adminUsers[idx];
    if (!u) return;
    const newName = String(u.draftName || '').trim();
    if (!newName) {
      wx.showToast({ title: '姓名不能为空', icon: 'none' });
      return;
    }
    wx.showLoading({ title: '保存姓名...' });
    try {
      await this.callApi('adminUpdateUserRole', { userId: u._id, name: newName });
      wx.hideLoading();
      wx.showToast({ title: '已更新工作人员姓名', icon: 'success' });
      this.loadAdminData();
    } catch (err) {
      wx.hideLoading();
      wx.showToast({ title: err.message, icon: 'none' });
    }
  },

  async onUserJobPickerChange(e) {
    const id = e.currentTarget.dataset.id;
    const idx = Number(e.detail.value || 0);
    const job = (this.data.jobOptions || ['化妆师', '摄影师', '客服'])[idx];
    if (!job) return;
    await this.changeUserJobTitle({ currentTarget: { dataset: { id, job } } });
  },

  async onUserRolePickerChange(e) {
    const id = e.currentTarget.dataset.id;
    const isAdminTarget = e.currentTarget.dataset.isadmin === true || e.currentTarget.dataset.isadmin === 'true';
    const roleValues = isAdminTarget ? ['viewer', 'editor', 'admin'] : ['viewer', 'editor', 'admin', 'disabled'];
    const idx = Number(e.detail.value || 0);
    const role = roleValues[idx];
    if (!role) return;
    await this.changeUserRole({ currentTarget: { dataset: { id, role } } });
  },

  async changeUserJobTitle(e) {
    const { id, job } = e.currentTarget.dataset;
    wx.showLoading({ title: '更新职位...' });
    try {
      await this.callApi('adminUpdateUserRole', { userId: id, jobTitle: job });
      wx.hideLoading();
      wx.showToast({ title: `职位已设为${job}`, icon: 'success' });
      this.loadAdminData();
    } catch (err) {
      wx.hideLoading();
      wx.showToast({ title: err.message, icon: 'none' });
    }
  },

  async changeUserRole(e) {
    const { id, role } = e.currentTarget.dataset;
    wx.showLoading({ title: '更新权限...' });
    try {
      await this.callApi('adminUpdateUserRole', { userId: id, role });
      wx.hideLoading();
      wx.showToast({ title: '权限已更新', icon: 'success' });
      this.loadAdminData();
    } catch (err) {
      wx.hideLoading();
      wx.showToast({ title: err.message, icon: 'none' });
    }
  },

  onAdminCfgInput(e) {
    const field = e.currentTarget.dataset.field;
    this.setData({ [`adminConfig.${field}`]: e.detail.value });
  },

  async saveAdminConfig() {
    wx.showLoading({ title: '验证并保存...' });
    try {
      await this.callApi('adminSaveConfig', { config: this.data.adminConfig });
      wx.hideLoading();
      this.setData({ hasCloudConfig: true, showAdminConfig: false });
      wx.showToast({ title: '绑定成功，正在同步', icon: 'success' });
      this.syncCloudDocs();
    } catch (err) {
      wx.hideLoading();
      wx.showModal({ title: '绑定失败', content: err.message, showCancel: false });
    }
  },

  // ========== AI 大模型配置、超级快录 & 档期助理 ==========

  toggleAdminAiBox() {
    this.setData({ showAdminAiConfig: !this.data.showAdminAiConfig });
  },

  selectAiPreset(e) {
    const preset = e.currentTarget.dataset.preset;
    const p = aiClient.AI_PRESETS[preset];
    if (!p) return;
    const next = Object.assign({}, this.data.adminAiConfig, { provider: preset });
    if (preset !== 'custom') {
      next.baseUrl = p.baseUrl;
      next.model = p.model;
    }
    this.setData({ adminAiConfig: next });
  },

  onAdminAiInput(e) {
    const field = e.currentTarget.dataset.field;
    this.setData({ [`adminAiConfig.${field}`]: e.detail.value });
  },

  onAdminAiAllowStaffChange(e) {
    this.setData({ 'adminAiConfig.allowStaff': !!e.detail.value });
  },

  async saveAdminAiConfig() {
    wx.showLoading({ title: '保存 AI 配置...' });
    try {
      await this.callApi('adminSaveAiConfig', { aiConfig: this.data.adminAiConfig });
      wx.hideLoading();
      const hasKey = !!String(this.data.adminAiConfig.apiKey || '').trim();
      this.setData({ hasAiConfig: hasKey, aiAvailableForMe: hasKey });
      this._cachedAiRuntimeCfg = Object.assign({}, this.data.adminAiConfig);
      wx.showToast({ title: 'AI 配置已保存', icon: 'success' });
    } catch (err) {
      wx.hideLoading();
      wx.showModal({ title: '保存失败', content: err.message, showCancel: false });
    }
  },

  async testAdminAiConfig() {
    wx.showLoading({ title: '测试模型连接...' });
    try {
      const reply = await aiClient.testAiConnection(this.data.adminAiConfig);
      wx.hideLoading();
      wx.showToast({ title: `成功：${String(reply || 'OK').slice(0, 14)}`, icon: 'success' });
    } catch (err) {
      wx.hideLoading();
      wx.showModal({ title: '连接失败', content: err.message, showCancel: false });
    }
  },

  async ensureAiRuntimeConfig() {
    if (this._cachedAiRuntimeCfg && this._cachedAiRuntimeCfg.apiKey) {
      return this._cachedAiRuntimeCfg;
    }
    const res = await this.callApi('getAiRuntimeConfig');
    this._cachedAiRuntimeCfg = res.aiConfig;
    return res.aiConfig;
  },

  async aiParseQuickBooking() {
    const rawText = String(this.data.quickRaw || '').trim();
    if (!rawText) {
      wx.showToast({ title: '请先输入或粘贴聊天记录', icon: 'none' });
      return;
    }
    this.setData({ aiParsing: true });
    try {
      const aiCfg = await this.ensureAiRuntimeConfig();
      const items = await aiClient.aiParseBooking(
        aiCfg,
        rawText,
        this.data.quickPhotoOptions || [],
        this.data.quickMakeupOptions || []
      );
      if (!items.length) {
        wx.showToast({ title: '未识别出有效订单', icon: 'none' });
      } else {
        const first = items[0];
        const sIdx = Math.max(0, this.data.sheetNames.indexOf(first.targetSheetName));
        this.setData({
          aiBatchItems: items.length > 1 ? items : [],
          quickSheetIndex: sIdx,
          quick: Object.assign({}, this.data.quick, first)
        });
        if (typeof this.checkQuickConflicts === 'function') this.checkQuickConflicts();
        wx.showToast({
          title: items.length > 1 ? `AI 拆出 ${items.length} 单，可批量写入` : 'AI 已精准填充',
          icon: 'success'
        });
      }
    } catch (err) {
      wx.showModal({ title: 'AI 解析失败', content: err.message, showCancel: false });
    } finally {
      this.setData({ aiParsing: false });
    }
  },

  previewQuickImage() {
    if (!this.data.quickImagePreview) return;
    wx.previewImage({ urls: [this.data.quickImagePreview] });
  },

  clearQuickImage() {
    this.setData({ quickImagePreview: '' });
  },

  aiParseQuickImage() {
    wx.chooseMedia({
      count: 1,
      mediaType: ['image'],
      sourceType: ['album', 'camera'],
      sizeType: ['compressed'],
      success: async (chooseRes) => {
        const file = chooseRes.tempFiles && chooseRes.tempFiles[0];
        if (!file || !file.tempFilePath) return;
        const tempPath = file.tempFilePath;
        this.setData({ quickImagePreview: tempPath, aiImageParsing: true });
        try {
          const aiCfg = await this.ensureAiRuntimeConfig();
          const fs = wx.getFileSystemManager();
          const base64 = fs.readFileSync(tempPath, 'base64');
          const ext = (tempPath.split('.').pop() || 'jpeg').toLowerCase();
          const mime = ext === 'png' ? 'image/png' : 'image/jpeg';
          const dataUrl = `data:${mime};base64,${base64}`;

          const items = await aiClient.aiParseBookingImage(
            aiCfg,
            dataUrl,
            this.data.quickPhotoOptions || [],
            this.data.quickMakeupOptions || []
          );
          if (!items.length) {
            wx.showToast({ title: '未从截图中识别到预约信息', icon: 'none' });
          } else {
            const first = items[0];
            const sIdx = Math.max(0, this.data.sheetNames.indexOf(first.targetSheetName));
            this.setData({
              aiBatchItems: items.length > 1 ? items : [],
              quickSheetIndex: sIdx,
              quick: Object.assign({}, this.data.quick, first)
            });
            if (typeof this.checkQuickConflicts === 'function') this.checkQuickConflicts();
            wx.showToast({
              title: items.length > 1 ? `识图拆出 ${items.length} 单，可批量写入` : '聊天截图已识别填充',
              icon: 'success'
            });
          }
        } catch (err) {
          wx.showModal({ title: '截图识别失败', content: err.message, showCancel: false });
        } finally {
          this.setData({ aiImageParsing: false });
        }
      }
    });
  },

  fillAiBatchItem(e) {
    const idx = Number(e.currentTarget.dataset.index);
    const it = this.data.aiBatchItems[idx];
    if (!it) return;
    const sIdx = Math.max(0, this.data.sheetNames.indexOf(it.targetSheetName));
    this.setData({
      quickSheetIndex: sIdx,
      quick: Object.assign({}, this.data.quick, it)
    });
    wx.showToast({ title: `已填入 ${it.customerName || '该单'}`, icon: 'none' });
  },

  clearAiBatchItems() {
    this.setData({ aiBatchItems: [] });
  },

  async batchWriteAiItems() {
    const items = [...this.data.aiBatchItems];
    if (!items.length) return;
    wx.showLoading({ title: `批量写入 ${items.length} 单...` });
    let ok = 0;
    try {
      for (const draft of items) {
        await this.callApi('appendBooking', { draft });
        ok += 1;
      }
      wx.hideLoading();
      this.setData({ aiBatchItems: [] });
      wx.showToast({ title: `成功写入 ${ok} 单`, icon: 'success' });
      this.syncCloudDocs();
    } catch (err) {
      wx.hideLoading();
      wx.showModal({ title: '部分写入失败', content: `已写入 ${ok} 单，失败原因：${err.message}`, showCancel: false });
      this.syncCloudDocs();
    }
  },

  openAiModal() {
    this.setData({ aiModalOpen: true });
  },

  closeAiModal() {
    this.setData({ aiModalOpen: false });
  },

  clearAiChat() {
    this.setData({ aiMessages: [] });
  },

  onAiInput(e) {
    this.setData({ aiInput: e.detail.value });
  },

  tapAiQuickPrompt(e) {
    const p = e.currentTarget.dataset.prompt;
    if (p) this.doSendAiQuestion(p);
  },

  sendAiChat() {
    this.doSendAiQuestion(this.data.aiInput);
  },

  async doSendAiQuestion(qText) {
    const q = String(qText || '').trim();
    if (!q || this.data.aiSending) return;
    const nextMsgs = [...this.data.aiMessages, { role: 'user', content: q }];
    this.setData({ aiMessages: nextMsgs, aiInput: '', aiSending: true });
    try {
      const aiCfg = await this.ensureAiRuntimeConfig();
      const reply = await aiClient.aiChat(aiCfg, {
        question: q,
        history: nextMsgs.slice(0, -1).slice(-6),
        records: (this._workbook && this._workbook.records) || [],
        user: this.data.user,
        isAdmin: this.data.isAdmin
      });
      this.setData({ aiMessages: [...this.data.aiMessages, { role: 'assistant', content: reply }] });
    } catch (err) {
      this.setData({ aiMessages: [...this.data.aiMessages, { role: 'assistant', content: `出错了：${err.message}` }] });
    } finally {
      this.setData({ aiSending: false });
    }
  },

  copyAiReply(e) {
    const idx = Number(e.currentTarget.dataset.index);
    const m = this.data.aiMessages[idx];
    if (!m || !m.content) return;
    wx.setClipboardData({
      data: m.content,
      success: () => wx.showToast({ title: '已复制话术', icon: 'success' })
    });
  }
});
