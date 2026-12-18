# 档期统计 (ScheduleStats iOS)

专为工作室档期表（如 `2027档期.xlsx`）定制的 iOS 原生统计 App。丢入 `.xlsx` 或 `.csv` 表格后，自动匹配 1月～12月工作表与固定表头，实时完成多维度统计与异常检测。

## 核心功能

- **多格式原生导入**：零第三方依赖，纯 Swift 解析 `.xlsx`（多 Sheet）与 `.csv`（自动兼容 UTF-8 / GB18030）；支持在**微信 / 文件 App** 中直接「用其他应用打开」导入。
- **按月份统计**：1月～12月订单数、定金合计、尾款合计、总额合计及全年汇总，点击任意月份可一键跳至筛选明细。
- **按摄影师 / 化妆师统计**：支持切换「全年」或「单月」，按接单数与总额自动排行，支持多人员单元格（如 `阿哲/大川`）自动拆分统计，点击可下钻查看个人明细。
- **多条件组合筛选**：按月份、摄影师、化妆师、预约日期、客人/备注关键词及「仅未付尾款 / 仅异常订单」自由组合筛选，实时汇总匹配金额。
- **异常与未付尾款提醒**：自动标出未付尾款、金额不平（定金 + 尾款 ≠ 总额）、未分配摄影师、未分配化妆师、缺少姓名/日期的订单。
- **一键复制微信对账报告**：总览、人员统计、筛选结果、异常清单均支持一键复制整齐的文字版汇总报告。

## 零 Xcode 云端自动编译 `.ipa`（GitHub Actions）

无需在本地安装 Xcode，按以下 3 步即可获取未签名 `.ipa`：

1. 在 GitHub 上新建一个仓库（公开或私有均可）。
2. 将本目录（`ScheduleStatsApp/` 内的全部文件，包含 `.github/workflows/build-ipa.yml`）推送到仓库的 `main` 分支：
   ```bash
   cd ScheduleStatsApp
   git init
   git add .
   git commit -m "Initial commit: ScheduleStats iOS app"
   git branch -M main
   git remote add origin https://github.com/<你的用户名>/<你的仓库名>.git
   git push -u origin main
   ```
3. 打开 GitHub 仓库的 **Actions** 页面 → 点进最新的 `Build Unsigned iOS IPA` 运行记录 → 等待 2～3 分钟编译完成 → 在页面底部 **Artifacts** 下载 `ScheduleStats-unsigned-ipa.zip`，解压即得 `ScheduleStats-unsigned.ipa`。

> **安装方式**：使用 TrollStore（巨魔）、AltStore、Sideloadly、爱思助手或自签证书工具即可将 `ScheduleStats-unsigned.ipa` 安装到 iPhone。

## 本机运行单元测试（无需 Xcode）

本工程核心解析与统计引擎独立封装在 `ScheduleCore` 中，可直接用 Swift 命令行运行测试：

```bash
swift test
```
