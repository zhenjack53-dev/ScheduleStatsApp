// 模糊一句话快录解析器（支持 "x先生 1/2 12:00 定金100 尾款299"）
const { fmtMoney } = require('./analyzer');

function parseFuzzyBooking(input, knownPhotographers = [], knownMakeupArtists = [], availableSheets = []) {
  let w = String(input || '')
    .replace(/：/g, ':')
    .replace(/[，,；;\n]/g, ' ');

  const d = {
    targetSheetName: availableSheets[0] || '1月',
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
    postRemark: ''
  };

  let m = w.match(/(^|[^\d])(1[3-9]\d{9})(?!\d)/);
  if (m) {
    d.contact = m[2];
    w = w.replace(m[2], ' ');
  }

  m = w.match(/(^|[^\d])([01]?\d|2[0-3]):([0-5]\d)(?!\d)/);
  if (m) {
    d.appointmentTime = `${String(m[2]).padStart(2, '0')}:${m[3]}`;
    w = w.replace(`${m[2]}:${m[3]}`, ' ');
  } else if ((m = w.match(/(上午|早上|中午|下午|晚上|晚)?\s*(\d{1,2})\s*点\s*(半|(\d{1,2})\s*分?)?/))) {
    let h = parseInt(m[2], 10);
    if (['下午', '晚上', '晚'].includes(m[1]) && h >= 1 && h <= 11) h += 12;
    const mm = m[3] === '半' ? 30 : (m[4] ? parseInt(m[4], 10) : 0);
    d.appointmentTime = `${String(h).padStart(2, '0')}:${String(mm).padStart(2, '0')}`;
    w = w.replace(m[0], ' ');
  }

  let monthNum = null;
  if ((m = w.match(/(?:\d{4}[/\-.年])?\s*(1[0-2]|0?[1-9])\s*月\s*(3[01]|[12]\d|0?[1-9])\s*[日号]?/))) {
    monthNum = parseInt(m[1], 10);
    d.appointmentDay = `${parseInt(m[2], 10)}日`;
    w = w.replace(m[0], ' ');
  } else if ((m = w.match(/(^|[^\d])(?:\d{4}[/\-.])?(1[0-2]|0?[1-9])[/\-](3[01]|[12]\d|0?[1-9])(?!\d)/))) {
    monthNum = parseInt(m[2], 10);
    d.appointmentDay = `${parseInt(m[3], 10)}日`;
    w = w.replace(m[0], m[1] + ' ');
  } else if ((m = w.match(/(^|[^\d])(1[0-2]|0?[1-9])\.(3[01]|[12]\d|0?[1-9])(?!\d)/))) {
    monthNum = parseInt(m[2], 10);
    d.appointmentDay = `${parseInt(m[3], 10)}日`;
    w = w.replace(m[0], m[1] + ' ');
  }

  if (monthNum) {
    const target = `${monthNum}月`;
    d.targetSheetName = availableSheets.includes(target)
      ? target
      : (availableSheets.find((s) => s.includes(target)) || target);
  }

  if ((m = w.match(/(?:定金|订金|定)[:\s¥￥]*(\d+(?:\.\d+)?)\s*元?/))) {
    d.deposit = m[1];
    w = w.replace(m[0], ' ');
  }
  if ((m = w.match(/(?:尾款|余款|尾)[:\s¥￥]*(\d+(?:\.\d+)?)\s*元?/))) {
    d.balance = m[1];
    w = w.replace(m[0], ' ');
  }
  if ((m = w.match(/(?:总额|总价|合计|总计|共|总)[:\s¥￥]*(\d+(?:\.\d+)?)\s*元?/))) {
    d.totalAmount = m[1];
    w = w.replace(m[0], ' ');
  }
  if (!d.totalAmount && (d.deposit || d.balance)) {
    d.totalAmount = fmtMoney((Number(d.deposit) || 0) + (Number(d.balance) || 0));
  }

  if ((m = w.match(/(?:摄影师|摄影|摄)[:\s]*([^\s]+)/))) {
    d.photographer = m[1];
    w = w.replace(m[0], ' ');
  }
  if ((m = w.match(/(?:化妆师|化妆|妆)[:\s]*([^\s]+)/))) {
    d.makeupArtist = m[1];
    w = w.replace(m[0], ' ');
  }

  if (!d.photographer && knownPhotographers.length) {
    const hits = knownPhotographers.filter((n) => n && w.includes(n));
    if (hits.length) {
      d.photographer = hits.join('/');
      hits.forEach((n) => { w = w.replace(n, ' '); });
    }
  }
  if (!d.makeupArtist && knownMakeupArtists.length) {
    const hits = knownMakeupArtists.filter((n) => n && w.includes(n));
    if (hits.length) {
      d.makeupArtist = hits.join('/');
      hits.forEach((n) => { w = w.replace(n, ' '); });
    }
  }

  if ((m = w.match(/([A-Za-z\u4e00-\u9fa5]{1,6}(?:先生|小姐|女士|同学|老师|总|哥|姐|夫妻|一家))/))) {
    d.customerName = m[1];
    w = w.replace(m[0], ' ');
  }

  const rest = w.trim().split(/\s+/).filter(Boolean);
  if (!d.customerName && rest.length) {
    d.customerName = rest.shift();
  }
  d.preRemark = rest.join(' ');
  return d;
}

const _spExports = { parseFuzzyBooking };
if (typeof module !== 'undefined' && module.exports) module.exports = _spExports;
if (typeof window !== 'undefined') window.OMSmartParser = _spExports;
