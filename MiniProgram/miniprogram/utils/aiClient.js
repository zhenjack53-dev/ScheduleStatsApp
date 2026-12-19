'use strict';

const AI_PRESETS = {
  deepseek: { label: 'DeepSeek（推荐）', baseUrl: 'https://api.deepseek.com/v1', model: 'deepseek-chat', visionModel: '', domain: 'https://api.deepseek.com' },
  zhipu: { label: '智谱（免费）', baseUrl: 'https://open.bigmodel.cn/api/paas/v4', model: 'glm-4-flash', visionModel: 'glm-4v-flash', domain: 'https://open.bigmodel.cn' },
  qwen: { label: '通义千问', baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1', model: 'qwen-plus', visionModel: 'qwen-vl-plus', domain: 'https://dashscope.aliyuncs.com' },
  moonshot: { label: 'Kimi', baseUrl: 'https://api.moonshot.cn/v1', model: 'moonshot-v1-8k', visionModel: 'moonshot-v1-8k-vision-preview', domain: 'https://api.moonshot.cn' },
  custom: { label: '自定义', baseUrl: '', model: '', visionModel: '', domain: '' }
};

function buildEndpoint(baseUrl) {
  let u = String(baseUrl || '').trim().replace(/\/+$/, '');
  if (!u) throw new Error('尚未填写大模型 API 地址');
  if (!/\/chat\/completions$/i.test(u)) u += '/chat/completions';
  return u;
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

function callLLM(aiConfig, messages, opts = {}) {
  return new Promise((resolve, reject) => {
    const apiKey = String((aiConfig && aiConfig.apiKey) || '').replace(/\s+/g, '');
    const model = String((aiConfig && aiConfig.model) || '').trim();
    if (!apiKey) return reject(new Error('尚未配置大模型 API Key'));
    if (apiKey.includes('...')) return reject(new Error('复制到了带省略号的缩写（如 16d3...SiUQ），请点智谱最右侧“复制”图标或“新建API Key”获取完整密钥'));
    if (!model) return reject(new Error('尚未填写模型名称'));
    let endpoint = '';
    try { endpoint = buildEndpoint(aiConfig.baseUrl); } catch (e) { return reject(e); }

    wx.request({
      url: endpoint,
      method: 'POST',
      timeout: 60000,
      header: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${apiKey}`
      },
      data: {
        model,
        messages,
        temperature: opts.temperature !== undefined ? opts.temperature : 0.2,
        max_tokens: /glm-4v/i.test(model) ? Math.min(opts.maxTokens || 1024, 1024) : (opts.maxTokens || 1600)
      },
      success(res) {
        if (res.statusCode < 200 || res.statusCode >= 300) {
          const msg = (res.data && res.data.error && (res.data.error.message || res.data.error)) || `HTTP ${res.statusCode}`;
          return reject(new Error(`大模型接口错误: ${msg}`));
        }
        const content = res.data && res.data.choices && res.data.choices[0] && res.data.choices[0].message && res.data.choices[0].message.content;
        if (!content) return reject(new Error('大模型未返回有效内容'));
        resolve(String(content).trim());
      },
      fail(err) {
        const em = (err && err.errMsg) || '网络请求失败';
        if (em.includes('url not in domain list')) {
          return reject(new Error('请先在微信公众平台「开发管理 → 服务器域名 → request合法域名」中添加该大模型域名'));
        }
        reject(new Error(`请求大模型失败：${em}`));
      }
    });
  });
}

async function testAiConnection(aiConfig) {
  return callLLM(aiConfig, [{ role: 'user', content: '请只回复“连接成功”四个字。' }], { temperature: 0, maxTokens: 32 });
}

function resolveVisionModel(aiConfig) {
  const provider = String((aiConfig && aiConfig.provider) || '').trim();
  const curModel = String((aiConfig && aiConfig.model) || '').trim();
  const baseUrl = String((aiConfig && aiConfig.baseUrl) || '').toLowerCase();
  if (provider === 'zhipu' || baseUrl.includes('bigmodel.cn')) return 'glm-4v-flash';
  if (provider === 'qwen' || baseUrl.includes('dashscope.aliyuncs.com')) return 'qwen-vl-plus';
  if (provider === 'moonshot' || baseUrl.includes('moonshot.cn')) return 'moonshot-v1-8k-vision-preview';
  if (provider === 'deepseek' || baseUrl.includes('deepseek.com')) {
    throw new Error('DeepSeek 暂不支持图片识别，请在「管理 → AI 大模型配置」切换为「智谱（免费）」或「通义千问」即可免费识别聊天截图');
  }
  return curModel;
}

function normalizeParsedItems(parsed) {
  const list = Array.isArray(parsed) ? parsed : [parsed];
  return list.filter((x) => x && typeof x === 'object').map((x) => {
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
      appointmentDay: String(x.appointmentDay || '').trim().replace(/号$/, '日'),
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
}

function buildBookingPrompt(knownPhotographers = [], knownMakeupArtists = []) {
  const nowText = getBeijingNowText();
  const cleanPgs = (knownPhotographers || []).filter((n) => n && !n.includes('主账号') && !n.includes('管理员'));
  const cleanMks = (knownMakeupArtists || []).filter((n) => n && !n.includes('主账号') && !n.includes('管理员'));
  return [
    '你是「橙月」摄影与化妆工作室的智能档期录入助手。',
    `当前北京时间：${nowText}。请根据当前时间准确换算“明天 / 后天 / 本周六 / 下周三”等相对日期。`,
    `已知摄影师名单（仅作纠错参考，未提及请留空）：${cleanPgs.length ? cleanPgs.join('、') : '无'}。`,
    `已知化妆师名单（仅作纠错参考，未提及请留空）：${cleanMks.length ? cleanMks.join('、') : '无'}。`,
    '请把内容中的一条或多条预约信息拆解为严格 JSON 数组（不要输出任何多余解释），每条订单包含字段：',
    'targetSheetName（例如 "12月"，必须为 "1月"~"12月" 之一）、customerName、contact、appointmentDay（统一格式如 "12月6日"）、appointmentTime（24小时制如 "11:00"）、deposit（纯数字字符串或空）、balance（纯数字字符串或空）、totalAmount（纯数字字符串，若给了定金和尾款则自动求和）、photographer（多人用 / 分隔）、makeupArtist（多人用 / 分隔）、preRemark（人数如“2位”/套餐/风格/外景等）、balanceStatus（"已结清" 或 "未结清"，默认 "未结清"）。',
    '重要提取规则：',
    '1. customerName（客人姓名）必须认真提取！包括真实姓名、称呼、微信昵称/网名（例如“小小鱼 13786679171”中电话前的“小小鱼”，或微信聊天顶部标题栏的客户备注名），绝不能因为像昵称/网名就留空！',
    '2. 如果聊天记录/截图中完全没有提到摄影师或化妆师，photographer 和 makeupArtist 必须填 ""，严禁自行猜测或随便填默认人员！',
    '3. 人数（如“2位”、“一家三口”）请写进 preRemark 备注中。',
    '4. 如果截图或聊天记录里出现转账记录/微信转账气泡/支付宝收款金额（例如“¥200.00”、“已收款 100”等），除非明确写明是“全款”或“尾款”，否则一律将该转账金额默认填入 deposit（定金）字段！',
    '5. 未提及的字段一律填空字符串 ""。只返回 JSON 数组。'
  ].join('\n');
}

async function aiParseBooking(aiConfig, rawText, knownPhotographers = [], knownMakeupArtists = []) {
  const sysPrompt = buildBookingPrompt(knownPhotographers, knownMakeupArtists);
  const content = await callLLM(
    aiConfig,
    [
      { role: 'system', content: sysPrompt },
      { role: 'user', content: rawText }
    ],
    { temperature: 0.1, maxTokens: 1024 }
  );
  return normalizeParsedItems(extractJsonBlock(content));
}

async function aiParseBookingImage(aiConfig, imageDataUrl, knownPhotographers = [], knownMakeupArtists = []) {
  const visionModel = resolveVisionModel(aiConfig);
  const visionCfg = Object.assign({}, aiConfig, { model: visionModel });
  const prompt = buildBookingPrompt(knownPhotographers, knownMakeupArtists) + '\n请仔细阅读这张微信聊天记录/订单/转账截图里的全部文字信息（包括聊天顶部备注名、电话前后的名字、以及橙色微信转账气泡或收款记录上的金额，转账金额默认视为定金 deposit），提取预约订单并返回 JSON 数组。';
  const content = await callLLM(
    visionCfg,
    [
      {
        role: 'user',
        content: [
          { type: 'text', text: prompt },
          { type: 'image_url', image_url: { url: imageDataUrl } }
        ]
      }
    ],
    { temperature: 0.1, maxTokens: 1024 }
  );
  return normalizeParsedItems(extractJsonBlock(content));
}

async function aiChat(aiConfig, { question, history = [], records = [], user = {}, isAdmin = false }) {
  const nowText = getBeijingNowText();
  const compactLines = (records || []).slice(0, 260).map((r) => {
    const base = `${r.sheetName}|${r.appointmentDay || ''}|${r.appointmentTime || ''}|${r.customerName || ''}|摄:${r.photographer || '-'}|妆:${r.makeupArtist || '-'}${r.combinedRemarks ? `|注:${r.combinedRemarks}` : ''}`;
    if (!isAdmin) return base;
    return `${base}|定:${r.deposit || 0}|尾:${r.balance || 0}|总:${r.effectiveTotal || 0}|${r.balanceStatus || '未结清'}`;
  });

  const sysPrompt = [
    `你是「橙月」摄影与化妆工作室的专属 AI 档期助理。当前北京时间：${nowText}。`,
    `当前登录用户：${user.name || '用户'}（职位：${user.jobTitle || '未设'}，权限：${isAdmin ? '管理员' : '员工'}）。`,
    isAdmin
      ? '用户是管理员，你可以统计营收、定金、尾款、未结清金额、员工业绩、排班空档，也可以帮写礼貌的微信提醒/催尾款话术。'
      : '重要安全规则：当前用户是非管理员员工，绝对不要估算或透露任何金额、定金、尾款、营业额数据；只回答排班安排、空档查询、客人备注与拍摄提醒话术。',
    '回答请简洁清晰、条理分明，如果用户让你写发给客人的微信话术，请直接给出可直接复制发送的温柔专业文案。',
    `以下是当前档期数据（共 ${records.length} 单，已展示前 ${compactLines.length} 单）：`,
    compactLines.length ? compactLines.join('\n') : '（暂无同步的档期数据）'
  ].join('\n');

  const msgs = [{ role: 'system', content: sysPrompt }];
  (history || []).slice(-6).forEach((h) => {
    if (h && (h.role === 'user' || h.role === 'assistant') && h.content) {
      msgs.push({ role: h.role, content: String(h.content).slice(0, 1200) });
    }
  });
  msgs.push({ role: 'user', content: question });

  return callLLM(aiConfig, msgs, { temperature: 0.4, maxTokens: 1500 });
}

module.exports = {
  AI_PRESETS,
  testAiConnection,
  aiParseBooking,
  aiParseBookingImage,
  aiChat
};
