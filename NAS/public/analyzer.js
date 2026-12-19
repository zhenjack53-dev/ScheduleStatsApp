// 橙月核心统计分析引擎（与 iOS ScheduleCore 1:1 保持口径一致）

function fmtMoney(v) {
  const n = Number(v || 0);
  return Math.abs(n - Math.round(n)) < 0.005 ? String(Math.round(n)) : n.toFixed(2);
}

function splitStaffNames(raw) {
  return String(raw || '')
    .trim()
    .split(/[/／\\、+＋,，;；&｜|·\s]+|(?:和|与|跟)/)
    .map((s) => s.trim())
    .filter(Boolean);
}

function parseMoney(raw) {
  const cleaned = String(raw || '').replace(/[¥￥,，元\s]/g, '');
  if (!cleaned) return { value: 0, hasValue: false };
  const n = Number(cleaned);
  return isNaN(n) ? { value: 0, hasValue: false } : { value: n, hasValue: true };
}

function formatDay(raw) {
  const s = String(raw || '').trim();
  if (!s) return '';
  const n = Number(s);
  if (!isNaN(n)) {
    if (n >= 30000 && n <= 70000) {
      const d = new Date(Date.UTC(1899, 11, 30) + Math.floor(n) * 86400000);
      return `${d.getUTCMonth() + 1}月${d.getUTCDate()}日`;
    }
    if (n >= 1 && n <= 31 && Math.abs(n - Math.floor(n)) < 0.0001) {
      return `${Math.floor(n)}日`;
    }
  }
  const m = s.match(/^(\d{4})-(\d{1,2})-(\d{1,2})/);
  if (m) return `${Number(m[2])}月${Number(m[3])}日`;
  return s;
}

function formatTime(raw) {
  const s = String(raw || '').trim();
  if (!s) return '';
  const n = Number(s);
  if (!isNaN(n)) {
    const frac = n >= 1 ? n - Math.floor(n) : n;
    if (frac > 0 && frac < 1) {
      const mins = Math.round(frac * 24 * 60);
      return `${String(Math.floor(mins / 60) % 24).padStart(2, '0')}:${String(mins % 60).padStart(2, '0')}`;
    }
  }
  return s;
}

function buildWorkbook(fileName, rawSheets) {
  const sheetNames = (rawSheets || []).map((s) => s.name);
  const records = [];

  (rawSheets || []).forEach((sheet) => {
    const rows = sheet.rows || [];
    if (!rows.length) return;
    let headerIdx = 0;
    for (let i = 0; i < Math.min(4, rows.length); i++) {
      const joined = rows[i].join(' ');
      if (joined.includes('客人姓名') || joined.includes('摄影师') || joined.includes('定金')) {
        headerIdx = i;
        break;
      }
    }
    const header = rows[headerIdx] || [];
    const cmap = {
      serialNo: 0, customerName: 1, contact: 2, appointmentDay: 3, appointmentTime: 4,
      preRemark: 5, deposit: 6, balance: 7, totalAmount: 8, makeupArtist: 9, photographer: 10, postRemark: 11,
      balanceStatus: 12
    };
    const remarks = [];
    header.forEach((rawH, i) => {
      const h = String(rawH || '').trim().replace(/\s+/g, '').replace(/（/g, '(').replace(/）/g, ')').replace(/：/g, ':').toLowerCase();
      if (h === 'no.' || h === 'no' || h === '序号') cmap.serialNo = i;
      else if (h.includes('客人姓名') || h === '姓名' || h.includes('客户')) cmap.customerName = i;
      else if (h.includes('联系方式') || h === '电话' || h.includes('微信')) cmap.contact = i;
      else if (h.includes('预约时间(日)') || (h.includes('日期') && !h.includes('时'))) cmap.appointmentDay = i;
      else if (h.includes('预约时间(时:分)') || h.includes('时:分') || (h.includes('时间') && !h.includes('(日)'))) cmap.appointmentTime = i;
      else if (h.includes('定金') || h.includes('订金')) cmap.deposit = i;
      else if (h.includes('尾款状态') || h.includes('结清')) cmap.balanceStatus = i;
      else if (h.includes('尾款')) cmap.balance = i;
      else if (h.includes('总额') || h.includes('总价') || h.includes('合计')) cmap.totalAmount = i;
      else if (h.includes('化妆')) cmap.makeupArtist = i;
      else if (h.includes('摄影')) cmap.photographer = i;
      else if (h.includes('备注')) remarks.push(i);
    });
    if (remarks.length >= 1) cmap.preRemark = remarks[0];
    if (remarks.length >= 2) cmap.postRemark = remarks[1];

    const cell = (row, idx) => (idx >= 0 && idx < row.length ? String(row[idx] || '').trim() : '');

    for (let rIdx = headerIdx + 1; rIdx < rows.length; rIdx++) {
      const row = rows[rIdx];
      const sn = cell(row, cmap.serialNo);
      const cn = cell(row, cmap.customerName);
      const ct = cell(row, cmap.contact);
      const rd = cell(row, cmap.appointmentDay);
      const rt = cell(row, cmap.appointmentTime);
      const pr = cell(row, cmap.preRemark);
      const dpS = cell(row, cmap.deposit);
      const blS = cell(row, cmap.balance);
      const ttS = cell(row, cmap.totalAmount);
      const mk = cell(row, cmap.makeupArtist);
      const pg = cell(row, cmap.photographer);
      const po = cell(row, cmap.postRemark);
      const rawStatus = cell(row, cmap.balanceStatus);

      if (![cn, ct, rd, rt, pr, dpS, blS, ttS, mk, pg, po].some(Boolean)) continue;
      if (cn === '合计' || cn === '总计' || sn === '合计' || sn === '总计') continue;

      const dep = parseMoney(dpS);
      const bal = parseMoney(blS);
      const tot = parseMoney(ttS);
      const effTotal = tot.hasValue ? tot.value : dep.value + bal.value;

      // 判定尾款结清状态：优先按 M 列「尾款状态」判断；若 M 列为空，全款付清(定金==总额>0)算已结清，其余算未结清
      let isBalancePaid = false;
      if (rawStatus) {
        if ((rawStatus.includes('已结清') || rawStatus.includes('已付') || rawStatus.includes('已收') || rawStatus === '结清') && !rawStatus.includes('未')) {
          isBalancePaid = true;
        } else {
          isBalancePaid = false;
        }
      } else if (tot.hasValue && tot.value > 0 && Math.abs(dep.value - tot.value) <= 0.01) {
        isBalancePaid = true;
      }

      const rec = {
        id: `${sheet.name}-${rIdx + 1}`,
        sheetName: sheet.name,
        rowNumber: rIdx + 1,
        serialNo: sn,
        customerName: cn,
        contact: ct,
        appointmentDay: formatDay(rd),
        appointmentTime: formatTime(rt),
        preRemark: pr,
        deposit: dep.value,
        balance: bal.value,
        totalAmount: tot.value,
        effectiveTotal: effTotal,
        depositText: fmtMoney(dep.value),
        balanceText: fmtMoney(bal.value),
        totalText: fmtMoney(effTotal),
        hasDepositValue: dep.hasValue,
        hasBalanceValue: bal.hasValue,
        hasTotalValue: tot.hasValue,
        makeupArtist: mk,
        photographer: pg,
        postRemark: po,
        isBalancePaid,
        balanceStatus: isBalancePaid ? '已结清' : '未结清',
        combinedRemarks: [pr, po].filter(Boolean).join(' | ')
      };
      rec.anomalies = detectAnomalies(rec);
      records.push(rec);
    }
  });

  return { fileName, sheetNames, records };
}

function detectAnomalies(r) {
  const types = [];
  if (!r.isBalancePaid) {
    types.push('未付尾款');
  }
  if (r.hasTotalValue) {
    if (Math.abs(r.deposit + r.balance - r.totalAmount) > 0.01) types.push('金额不平');
  } else if (r.deposit > 0 || r.balance > 0) {
    types.push('金额不平');
  }
  if (!splitStaffNames(r.photographer).length) types.push('未分配摄影师');
  if (!splitStaffNames(r.makeupArtist).length) types.push('未分配化妆师');
  if (!r.customerName.trim() || !r.appointmentDay.trim()) types.push('信息缺失');
  return types;
}

function summarize(records) {
  let dep = 0, bal = 0, rev = 0;
  (records || []).forEach((r) => {
    dep += r.deposit;
    bal += r.balance;
    rev += r.effectiveTotal;
  });
  return {
    orderCount: (records || []).length,
    totalDeposit: dep,
    totalBalance: bal,
    totalRevenue: rev,
    depositText: fmtMoney(dep),
    balanceText: fmtMoney(bal),
    revenueText: fmtMoney(rev)
  };
}

function staffShareForRecord(r, staffName, role) {
  if (!staffName || staffName === '__UNASSIGNED__') return 1;
  const calc = (fieldVal) => {
    const names = splitStaffNames(fieldVal);
    if (!names.length) return 0;
    const count = names.filter((n) => n === staffName).length;
    return count > 0 ? count / names.length : 0;
  };
  if (role === 'photographer') return calc(r.photographer);
  if (role === 'makeupArtist') return calc(r.makeupArtist);
  const pShare = calc(r.photographer);
  const mShare = calc(r.makeupArtist);
  if (pShare > 0 && mShare > 0) return Math.min(1, pShare + mShare);
  return pShare || mShare || 0;
}

function summarizeForStaff(records, staffName, role) {
  if (!staffName || staffName === '__UNASSIGNED__') return summarize(records);
  let dep = 0;
  let bal = 0;
  let rev = 0;
  (records || []).forEach((r) => {
    const share = staffShareForRecord(r, staffName, role);
    dep += (r.deposit || 0) * share;
    bal += (r.balance || 0) * share;
    rev += (r.effectiveTotal || 0) * share;
  });
  return {
    orderCount: (records || []).length,
    totalDeposit: dep,
    totalBalance: bal,
    totalRevenue: rev,
    depositText: fmtMoney(dep),
    balanceText: fmtMoney(bal),
    revenueText: fmtMoney(rev),
    isSplitByStaff: true
  };
}

function monthlyStats(wb) {
  return (wb.sheetNames || []).map((name) => {
    const recs = wb.records.filter((r) => r.sheetName === name);
    const s = summarize(recs);
    const anomalyCount = recs.filter((r) => r.anomalies.length > 0).length;
    return Object.assign({ sheetName: name, anomalyCount }, s);
  });
}

// 多人同单各记1单+金额平分；同人同单多次出现合并归入该人名下按份数归集金额
function staffStats(wb, role, sheetName) {
  const scoped = sheetName ? wb.records.filter((r) => r.sheetName === sheetName) : wb.records;
  const map = {};
  const unassigned = [];

  scoped.forEach((r) => {
    const names = splitStaffNames(role === 'photographer' ? r.photographer : r.makeupArtist);
    if (!names.length) {
      unassigned.push(r);
      return;
    }
    const occ = {};
    names.forEach((n) => { occ[n] = (occ[n] || 0) + 1; });
    Object.keys(occ).forEach((name) => {
      const share = occ[name] / names.length;
      if (!map[name]) {
        map[name] = { name, orderCount: 0, dep: 0, bal: 0, rev: 0, isUnassigned: false };
      }
      map[name].orderCount += 1;
      map[name].dep += r.deposit * share;
      map[name].bal += r.balance * share;
      map[name].rev += r.effectiveTotal * share;
    });
  });

  const arr = Object.values(map)
    .sort((a, b) => b.orderCount - a.orderCount || b.rev - a.rev || a.name.localeCompare(b.name))
    .map((x) => Object.assign(x, {
      depositText: fmtMoney(x.dep),
      balanceText: fmtMoney(x.bal),
      revenueText: fmtMoney(x.rev)
    }));

  if (unassigned.length) {
    const u = summarize(unassigned);
    arr.push({
      name: role === 'photographer' ? '未分配摄影师' : '未分配化妆师',
      orderCount: u.orderCount,
      dep: u.totalDeposit,
      bal: u.totalBalance,
      rev: u.totalRevenue,
      depositText: u.depositText,
      balanceText: u.balanceText,
      revenueText: u.revenueText,
      isUnassigned: true
    });
  }

  const maxCount = Math.max(1, ...arr.map((i) => i.orderCount));
  return arr.map((i) => Object.assign(i, { barPercent: Math.max(6, Math.round((i.orderCount / maxCount) * 100)) }));
}

function allStaffNames(wb, role) {
  const set = new Set();
  (wb.records || []).forEach((r) => {
    splitStaffNames(role === 'photographer' ? r.photographer : r.makeupArtist).forEach((n) => set.add(n));
  });
  return Array.from(set).sort();
}

function buildOverviewReport(wb) {
  const tot = summarize(wb.records);
  const months = monthlyStats(wb).filter((m) => m.orderCount > 0);
  const lines = [
    `【${wb.fileName} 档期统计汇总】`,
    `总订单：${tot.orderCount} 单`,
    `定金合计：¥${tot.depositText}`,
    `尾款合计：¥${tot.balanceText}`,
    `总额合计：¥${tot.revenueText}`,
    '',
    '— 各月明细 —'
  ];
  if (!months.length) {
    lines.push('暂无订单记录');
  } else {
    months.forEach((m) => {
      lines.push(`• ${m.sheetName}：${m.orderCount}单 | 定金 ¥${m.depositText} | 尾款 ¥${m.balanceText} | 总额 ¥${m.revenueText}`);
    });
  }
  return lines.join('\n');
}

const _exports = {
  fmtMoney,
  splitStaffNames,
  buildWorkbook,
  summarize,
  summarizeForStaff,
  monthlyStats,
  staffStats,
  allStaffNames,
  buildOverviewReport
};
if (typeof module !== 'undefined' && module.exports) module.exports = _exports;
if (typeof window !== 'undefined') window.OMAnalyzer = _exports;
