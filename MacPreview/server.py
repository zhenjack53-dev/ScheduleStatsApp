#!/usr/bin/env python3
"""橙月 · 档期统计 Mac 本地预览服务（1:1 还原 iOS App 全部功能与腾讯文档 OpenAPI v3）"""
import cgi
import csv
import io
import json
import os
import re
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zipfile
from datetime import datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
APP_DIR = os.path.dirname(BASE_DIR)
WORK_DIR = os.path.dirname(APP_DIR)
ICON_PATH = os.path.join(APP_DIR, "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
DEMO_XLSX = os.path.join(WORK_DIR, "2027档期_测试数据.xlsx")
PORT = int(os.environ.get("PORT", "8787"))


# ---------- XLSX / CSV 解析（与 Swift ScheduleCore 规则一致） ----------

def col_to_idx(ref: str) -> int:
    m = re.match(r"([A-Za-z]+)", ref or "")
    if not m:
        return 0
    idx = 0
    for ch in m.group(1).upper():
        idx = idx * 26 + (ord(ch) - ord("A") + 1)
    return idx - 1


def parse_xlsx_bytes(data: bytes):
    ns = {"m": "http://schemas.openxmlformats.org/spreadsheetml/2006/main"}
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        names = set(z.namelist())
        sst = []
        if "xl/sharedStrings.xml" in names:
            root = ET.fromstring(z.read("xl/sharedStrings.xml"))
            for si in root.findall("m:si", ns):
                sst.append("".join(t.text or "" for t in si.findall(".//m:t", ns)))
        wb = ET.fromstring(z.read("xl/workbook.xml"))
        rels = ET.fromstring(z.read("xl/_rels/workbook.xml.rels"))
        rel_map = {r.attrib["Id"]: r.attrib["Target"] for r in rels}
        sheets = []
        for s in wb.findall(".//m:sheet", ns):
            sname = s.attrib["name"]
            rid = s.attrib.get("{http://schemas.openxmlformats.org/officeDocument/2006/relationships}id")
            target = (rel_map.get(rid) or "").lstrip("/")
            if not target.startswith("xl/"):
                target = "xl/" + target
            if target not in names:
                continue
            sroot = ET.fromstring(z.read(target))
            rows = []
            for r in sroot.findall(".//m:sheetData/m:row", ns):
                cells = {}
                for c in r.findall("m:c", ns):
                    idx = col_to_idx(c.attrib.get("r", ""))
                    t = c.attrib.get("t", "")
                    v = c.find("m:v", ns)
                    isel = c.find("m:is", ns)
                    val = ""
                    if t == "s" and v is not None and v.text is not None:
                        si_idx = int(v.text)
                        val = sst[si_idx] if 0 <= si_idx < len(sst) else ""
                    elif t == "inlineStr" and isel is not None:
                        val = "".join(x.text or "" for x in isel.findall(".//m:t", ns))
                    elif v is not None and v.text is not None:
                        val = v.text
                    if val != "":
                        cells[idx] = val
                if cells:
                    mx = max(cells.keys())
                    rows.append([cells.get(i, "") for i in range(mx + 1)])
            sheets.append({"name": sname, "rows": rows})
        return sheets


def parse_csv_bytes(data: bytes, sheet_name: str):
    if data.startswith(b"\xef\xbb\xbf"):
        data = data[3:]
    text = None
    for enc in ("utf-8", "gb18030", "utf-16"):
        try:
            text = data.decode(enc)
            break
        except Exception:
            continue
    if text is None:
        raise ValueError("无法解码 CSV 文件")
    rows = [r for r in csv.reader(io.StringIO(text)) if any(c.strip() for c in r)]
    return [{"name": sheet_name, "rows": rows}]


def format_excel_day(raw: str) -> str:
    raw = (raw or "").strip()
    if not raw:
        return ""
    try:
        num = float(raw)
        if 30000 <= num <= 70000:
            d = datetime(1899, 12, 30) + timedelta(days=int(num))
            return f"{d.month}月{d.day}日"
        if 1 <= num <= 31 and abs(num - round(num)) < 1e-4:
            return f"{int(round(num))}日"
    except ValueError:
        pass
    m = re.match(r"^(\d{4})-(\d{1,2})-(\d{1,2})", raw)
    if m:
        return f"{int(m.group(2))}月{int(m.group(3))}日"
    return raw


def format_excel_time(raw: str) -> str:
    raw = (raw or "").strip()
    if not raw:
        return ""
    try:
        num = float(raw)
        frac = num - int(num) if num >= 1 else num
        if 0 < frac < 1:
            mins = round(frac * 24 * 60)
            return f"{(mins // 60) % 24:02d}:{mins % 60:02d}"
    except ValueError:
        pass
    return raw


def parse_money(raw: str):
    cleaned = re.sub(r"[¥￥,，元\s]", "", raw or "")
    if not cleaned:
        return 0.0, False
    try:
        return float(cleaned), True
    except ValueError:
        return 0.0, False


def build_workbook(file_name: str, raw_sheets):
    records = []
    sheet_names = [s["name"] for s in raw_sheets]
    for s in raw_sheets:
        sname = s["name"]
        rows = s["rows"]
        if not rows:
            continue
        header_idx = 0
        for i in range(min(4, len(rows))):
            j = " ".join(rows[i])
            if "客人姓名" in j or "摄影师" in j or "定金" in j:
                header_idx = i
                break
        header = rows[header_idx]
        cmap = dict(serialNo=0, customerName=1, contact=2, appointmentDay=3, appointmentTime=4,
                    preRemark=5, deposit=6, balance=7, totalAmount=8, makeupArtist=9, photographer=10, postRemark=11)
        remarks = []
        for i, raw_h in enumerate(header):
            h = raw_h.strip().replace(" ", "").replace("（", "(").replace("）", ")").replace("：", ":").lower()
            if h in ("no.", "no", "序号"):
                cmap["serialNo"] = i
            elif "客人姓名" in h or h == "姓名" or "客户" in h:
                cmap["customerName"] = i
            elif "联系方式" in h or "电话" in h or "微信" in h:
                cmap["contact"] = i
            elif "预约时间(日)" in h or ("日期" in h and "时" not in h):
                cmap["appointmentDay"] = i
            elif "预约时间(时:分)" in h or "时:分" in h or ("时间" in h and "(日)" not in h):
                cmap["appointmentTime"] = i
            elif "定金" in h or "订金" in h:
                cmap["deposit"] = i
            elif "尾款" in h:
                cmap["balance"] = i
            elif "总额" in h or "总价" in h or "合计" in h:
                cmap["totalAmount"] = i
            elif "化妆" in h:
                cmap["makeupArtist"] = i
            elif "摄影" in h:
                cmap["photographer"] = i
            elif "备注" in h:
                remarks.append(i)
        if len(remarks) >= 1:
            cmap["preRemark"] = remarks[0]
        if len(remarks) >= 2:
            cmap["postRemark"] = remarks[1]

        def cell(row, idx):
            return row[idx].strip() if 0 <= idx < len(row) else ""

        for r_idx in range(header_idx + 1, len(rows)):
            row = rows[r_idx]
            sn = cell(row, cmap["serialNo"])
            cn = cell(row, cmap["customerName"])
            ct = cell(row, cmap["contact"])
            rd = cell(row, cmap["appointmentDay"])
            rt = cell(row, cmap["appointmentTime"])
            pr = cell(row, cmap["preRemark"])
            dp_s = cell(row, cmap["deposit"])
            bl_s = cell(row, cmap["balance"])
            tt_s = cell(row, cmap["totalAmount"])
            mk = cell(row, cmap["makeupArtist"])
            pg = cell(row, cmap["photographer"])
            po = cell(row, cmap["postRemark"])
            if not any([cn, ct, rd, rt, pr, dp_s, bl_s, tt_s, mk, pg, po]):
                continue
            if cn in ("合计", "总计") or sn in ("合计", "总计"):
                continue
            dep, has_dep = parse_money(dp_s)
            bal, has_bal = parse_money(bl_s)
            tot, has_tot = parse_money(tt_s)
            records.append({
                "id": f"{sname}-{r_idx+1}",
                "sheetName": sname,
                "rowNumber": r_idx + 1,
                "serialNo": sn,
                "customerName": cn,
                "contact": ct,
                "appointmentDay": format_excel_day(rd),
                "appointmentTime": format_excel_time(rt),
                "preRemark": pr,
                "deposit": dep,
                "balance": bal,
                "totalAmount": tot,
                "hasDepositValue": has_dep,
                "hasBalanceValue": has_bal,
                "hasTotalValue": has_tot,
                "makeupArtist": mk,
                "photographer": pg,
                "postRemark": po,
            })
    return {"fileName": file_name, "sheetNames": sheet_names, "records": records}


# ---------- 腾讯文档 OpenAPI v3 代理 ----------

def td_request(url: str, method: str, cfg: dict, body=None):
    headers = {
        "Access-Token": cfg["accessToken"].strip(),
        "Client-Id": cfg["clientId"].strip(),
        "Open-Id": cfg["openId"].strip(),
        "Accept": "application/json",
    }
    data = None
    if body is not None:
        data = json.dumps(body).encode("utf-8")
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=25) as resp:
        obj = json.loads(resp.read().decode("utf-8"))
    if obj.get("ret", 0) != 0:
        raise RuntimeError(f"腾讯文档错误 ({obj.get('ret')}): {obj.get('msg')}")
    if obj.get("code", 0) != 0:
        raise RuntimeError(f"腾讯文档错误 ({obj.get('code')}): {obj.get('message')}")
    return obj


def td_resolve_file_id(cfg: dict) -> str:
    inp = (cfg.get("resolvedFileId") or cfg.get("documentInput") or "").strip()
    if "$" in inp and "://" not in inp:
        return inp
    m = re.search(r"docs\.qq\.com/(?:sheet|doc|smartsheet)/([A-Za-z0-9_\-]+)", inp)
    encoded = m.group(1) if m else inp.split("/")[-1].split("?")[0]
    url = f"https://docs.qq.com/openapi/drive/v2/util/converter?type=2&value={urllib.parse.quote(encoded)}"
    obj = td_request(url, "GET", cfg)
    d = obj.get("data", {})
    fid = d.get("fileID") or d.get("fileId")
    if not fid:
        raise RuntimeError("未能获取 fileID")
    return fid


def td_extract_cell(cell_obj: dict) -> str:
    cv = cell_obj.get("cellValue") or {}
    if "text" in cv and cv["text"] is not None:
        return str(cv["text"])
    if "time" in cv and isinstance(cv["time"], dict):
        t = cv["time"]
        if t.get("month") and t.get("day"):
            return f"{t['month']}月{t['day']}日"
        if t.get("hour") is not None or t.get("minute") is not None:
            return f"{int(t.get('hour', 0)):02d}:{int(t.get('minute', 0)):02d}"
        return ""
    if "number" in cv and cv["number"] is not None:
        num = float(cv["number"])
        return str(int(round(num))) if abs(num - round(num)) < 1e-4 else str(num)
    if "select" in cv and isinstance(cv["select"], dict):
        opts = {o.get("id"): o.get("text", "") for o in cv["select"].get("options", [])}
        return "/".join(opts.get(v, "") for v in cv["select"].get("value", []) if opts.get(v))
    if "link" in cv and isinstance(cv["link"], dict):
        return str(cv["link"].get("text", ""))
    if "location" in cv and isinstance(cv["location"], dict):
        return str(cv["location"].get("name", ""))
    return ""


def td_fetch_sheets(fid: str, cfg: dict):
    url = f"https://docs.qq.com/openapi/spreadsheet/v3/files/{urllib.parse.quote(fid)}"
    obj = td_request(url, "GET", cfg)
    return (obj.get("data") or obj).get("properties", [])


def td_fetch_range(fid: str, sid: str, rng: str, cfg: dict):
    url = f"https://docs.qq.com/openapi/spreadsheet/v3/files/{urllib.parse.quote(fid)}/{urllib.parse.quote(sid)}/{urllib.parse.quote(rng)}"
    obj = td_request(url, "GET", cfg)
    gd = (obj.get("data") or obj).get("gridData") or {}
    rows_raw = gd.get("rows") or []
    sample_tf = None
    if len(rows_raw) > 1:
        for c in rows_raw[1].get("values") or []:
            tf = (c.get("cellFormat") or {}).get("textFormat")
            if tf and (tf.get("font") or tf.get("fontSize")):
                sample_tf = tf
                break
    rows = [[td_extract_cell(c) for c in (r.get("values") or [])] for r in rows_raw]
    return rows, sample_tf


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _send_json(self, obj, code=200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = urllib.parse.urlparse(self.path).path
        if path in ("/", "/index.html"):
            with open(os.path.join(BASE_DIR, "index.html"), "rb") as f:
                data = f.read()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        elif path == "/icon.png" and os.path.exists(ICON_PATH):
            with open(ICON_PATH, "rb") as f:
                data = f.read()
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        elif path == "/api/load-demo":
            try:
                if os.path.exists(DEMO_XLSX):
                    with open(DEMO_XLSX, "rb") as f:
                        sheets = parse_xlsx_bytes(f.read())
                    self._send_json(build_workbook(os.path.basename(DEMO_XLSX), sheets))
                else:
                    self._send_json({"error": "未找到测试表格"}, 404)
            except Exception as e:
                self._send_json({"error": str(e)}, 500)
        else:
            self.send_error(404)

    def do_POST(self):
        path = urllib.parse.urlparse(self.path).path
        try:
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length)
            if path == "/api/parse-file":
                fname = urllib.parse.unquote(self.headers.get("X-File-Name", "imported.xlsx"))
                ext = os.path.splitext(fname)[1].lower()
                if ext == ".xlsx":
                    sheets = parse_xlsx_bytes(raw)
                elif ext == ".csv":
                    sheets = parse_csv_bytes(raw, os.path.splitext(fname)[0] or "导入表格")
                else:
                    raise ValueError(f"不支持的文件格式：{ext}")
                self._send_json(build_workbook(fname, sheets))
            elif path == "/api/tencent/sync":
                cfg = json.loads(raw.decode("utf-8"))
                fid = td_resolve_file_id(cfg)
                props = td_fetch_sheets(fid, cfg)
                raw_sheets = []
                for p in props:
                    max_r = max(50, min(max(int(p.get("rowCount", 0)) + 5, 100), 500))
                    rows, _ = td_fetch_range(fid, p["sheetId"], f"A1:L{max_r}", cfg)
                    raw_sheets.append({"name": p["title"], "rows": rows})
                wb = build_workbook(cfg.get("displayTitle") or "腾讯文档档期表", raw_sheets)
                self._send_json({"workbook": wb, "fileId": fid})
            elif path == "/api/tencent/append":
                payload = json.loads(raw.decode("utf-8"))
                cfg = payload["config"]
                draft = payload["draft"]
                fid = td_resolve_file_id(cfg)
                props = td_fetch_sheets(fid, cfg)
                tname = (draft.get("targetSheetName") or "1月").strip()
                target = next((p for p in props if p["title"] == tname), None) or next((p for p in props if tname in p["title"]), None) or props[0]
                max_r = max(100, min(int(target.get("rowCount", 0)) + 20, 500))
                rows, sample_tf = td_fetch_range(fid, target["sheetId"], f"A1:L{max_r}", cfg)
                last_used, data_cnt = 0, 0
                for idx, row in enumerate(rows):
                    if idx >= 1 and any(c.strip() for c in row[1:]):
                        last_used = idx
                        data_cnt += 1
                tf = {"font": "Microsoft YaHei", "fontSize": 11}
                if sample_tf:
                    if sample_tf.get("font"):
                        tf["font"] = sample_tf["font"]
                    if sample_tf.get("fontSize"):
                        tf["fontSize"] = sample_tf["fontSize"]
                cf = {"textFormat": tf}
                cells = [
                    str(data_cnt + 1),
                    draft.get("customerName", ""),
                    draft.get("contact", ""),
                    draft.get("appointmentDay", ""),
                    draft.get("appointmentTime", ""),
                    draft.get("preRemark", ""),
                    draft.get("deposit", ""),
                    draft.get("balance", ""),
                    draft.get("totalAmount", ""),
                    draft.get("makeupArtist", ""),
                    draft.get("photographer", ""),
                    draft.get("postRemark", ""),
                ]
                vals = []
                for idx, txt in enumerate(cells):
                    s = str(txt).strip()
                    if idx in (0, 6, 7, 8) and s:
                        try:
                            vals.append({"cellValue": {"number": float(s)}, "cellFormat": cf})
                            continue
                        except ValueError:
                            pass
                    vals.append({"cellValue": {"text": s}, "cellFormat": cf})
                url = f"https://docs.qq.com/openapi/spreadsheet/v3/files/{urllib.parse.quote(fid)}/batchUpdate"
                td_request(url, "POST", cfg, {
                    "requests": [{
                        "updateRangeRequest": {
                            "sheetId": target["sheetId"],
                            "gridData": {"startRow": last_used + 1, "startColumn": 0, "rows": [{"values": vals}]}
                        }
                    }]
                })
                self._send_json({"sheetTitle": target["title"], "rowNumber": last_used + 2, "fileId": fid})
            else:
                self.send_error(404)
        except Exception as e:
            self._send_json({"error": str(e)}, 500)


if __name__ == "__main__":
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print(f"橙月 Mac 预览服务已启动：http://127.0.0.1:{PORT}", flush=True)
    srv.serve_forever()
