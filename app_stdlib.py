#!/usr/bin/env python3
"""Cloudflare DNS Manager - Python standard library only."""
import base64, hashlib, hmac, html, http.cookies, http.server, ipaddress
import json, os, secrets, ssl, threading, time, urllib.error, urllib.request
from urllib.parse import parse_qs

DATA="/etc/cf-dns-manager"
with open(DATA+"/config.json", encoding="utf-8") as f: CFG=json.load(f)
with open(DATA+"/token", encoding="utf-8") as f: TOKEN=f.read().strip()
SECRET=CFG["secret_key"].encode()
SESSIONS={}
LOCK=threading.Lock()
PORT=int(CFG.get("port",18765))

def esc(x): return html.escape(str(x), quote=True)

def cf_api(method,path,payload=None):
    data=None if payload is None else json.dumps(payload).encode()
    req=urllib.request.Request("https://api.cloudflare.com/client/v4"+path,data=data,method=method,
        headers={"Authorization":"Bearer "+TOKEN,"Content-Type":"application/json"})
    try:
        with urllib.request.urlopen(req,timeout=20) as r: result=json.load(r)
    except urllib.error.HTTPError as e:
        try: body=json.loads(e.read().decode())
        except Exception: body={}
        raise RuntimeError("; ".join(x.get("message","") for x in body.get("errors",[])) or "HTTP "+str(e.code))
    if not result.get("success"):
        raise RuntimeError("; ".join(x.get("message","Cloudflare API error") for x in result.get("errors",[])))
    return result.get("result")

def public_ip():
    last=None
    for url in ("https://api.ipify.org","https://icanhazip.com"):
        try:
            with urllib.request.urlopen(url,timeout=8) as r: return str(ipaddress.ip_address(r.read().decode().strip()))
        except Exception as e: last=e
    raise RuntimeError("تشخیص IP عمومی ناموفق بود: "+str(last))

def page(title,body,message=""):
    note=f'<div class="notice">{esc(message)}</div>' if message else ""
    return f"""<!doctype html><html lang="fa" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>{esc(title)}</title><style>
*{{box-sizing:border-box}}body{{margin:0;background:#101827;color:#e8eef8;font-family:Tahoma,Arial,sans-serif;line-height:1.8}}.wrap{{max-width:850px;margin:35px auto;padding:18px}}.card{{background:#1b293b;border:1px solid #34465d;border-radius:14px;padding:22px;margin:14px 0}}h1{{font-size:23px;margin:0 0 8px}}h2{{font-size:18px;margin:0 0 14px}}.muted,small{{color:#aab8ca;font-size:13px}}input,button{{font:inherit;border-radius:8px;padding:11px 13px}}input{{width:100%;background:#0e1928;color:white;border:1px solid #53677f;margin:6px 0 12px}}button{{border:0;background:#2878d0;color:white;cursor:pointer;font-weight:bold}}.secondary{{background:#40536a}}.row{{display:flex;justify-content:space-between;gap:12px;align-items:center;padding:11px 0;border-bottom:1px solid #34465d}}.tag{{border-radius:20px;padding:2px 10px;font-size:12px;background:#284e3d;color:#a8f0c4}}.off{{background:#3d4652;color:#d4deea}}.notice{{padding:10px 13px;background:#253b53;border-radius:8px;margin:10px 0;overflow-wrap:anywhere}}a{{color:#9bcaff}}</style></head><body><main class="wrap"><h1>مدیریت DNS کلادفلر</h1><div class="muted">به‌روزرسانی سه رکورد A با حفظ وضعیت Proxy</div>{note}{body}</main></body></html>"""

class Handler(http.server.BaseHTTPRequestHandler):
    server_version="CF-DNS-Manager"
    def log_message(self,fmt,*args): print("%s - %s"%(self.client_address[0],fmt%args),flush=True)
    def session(self):
        c=http.cookies.SimpleCookie(self.headers.get("Cookie",""))
        morsel=c.get("cf_session")
        if not morsel: return None
        raw=morsel.value
        try: sid,sig=raw.split(".",1)
        except ValueError: return None
        expected=hmac.new(SECRET,sid.encode(),hashlib.sha256).hexdigest()
        if not hmac.compare_digest(sig,expected): return None
        with LOCK:
            s=SESSIONS.get(sid)
            if not s or s["expires"]<time.time():
                SESSIONS.pop(sid,None); return None
            s["expires"]=time.time()+1800
            return sid,s
    def send(self,status,body,headers=None):
        data=body.encode("utf-8")
        self.send_response(status); self.send_header("Content-Type","text/html; charset=utf-8")
        self.send_header("Content-Length",str(len(data))); self.send_header("X-Content-Type-Options","nosniff")
        self.send_header("Referrer-Policy","no-referrer"); self.send_header("Cache-Control","no-store")
        for k,v in (headers or {}).items(): self.send_header(k,v)
        self.end_headers(); self.wfile.write(data)
    def redirect(self,path,cookie=None):
        self.send_response(303); self.send_header("Location",path); self.send_header("Cache-Control","no-store")
        if cookie: self.send_header("Set-Cookie",cookie)
        self.send_header("Content-Length","0"); self.end_headers()
    def form(self):
        n=int(self.headers.get("Content-Length","0"))
        if n>16384: raise ValueError("درخواست بیش از حد بزرگ است.")
        return {k:v[0] for k,v in parse_qs(self.rfile.read(n).decode(),keep_blank_values=True).items()}
    def token_for(self,sid): return hmac.new(SECRET,sid.encode(),hashlib.sha256).hexdigest()
    def do_GET(self):
        path=self.path.split("?",1)[0]
        query=parse_qs(self.path.split("?",1)[1]) if "?" in self.path else {}
        sess=self.session()
        if path=="/login" or (path=="/" and not sess):
            csrf=secrets.token_urlsafe(24)
            sid=secrets.token_urlsafe(32)
            with LOCK: SESSIONS[sid]={"csrf":csrf,"ok":False,"expires":time.time()+1800}
            cookie=f"cf_session={sid}.{self.token_for(sid)}; Path=/; HttpOnly; Secure; SameSite=Strict"
            body=f'<div class="card"><h2>ورود به پنل</h2><form method="post" action="/login"><input type="hidden" name="csrf" value="{csrf}"><label>رمز عبور پنل</label><input type="password" name="password" required autofocus><button>ورود</button></form></div>'
            self.send(200,page("ورود",body),{"Set-Cookie":cookie}); return
        if path!="/": self.send(404,"Not found"); return
        if not sess or not sess[1]["ok"]: self.redirect("/login"); return
        sid,s=sess
        rows=[]
        for r in CFG["records"]:
            try:
                rec=cf_api("GET",f'/zones/{r["zone_id"]}/dns_records/{r["record_id"]}')
                rows.append((r,rec.get("content","نامشخص"),bool(rec.get("proxied"))))
            except Exception as e: rows.append((r,"خطا: "+str(e),bool(r["proxied"])))
        items="".join(f'<div class="row"><div><b>{esc(r["name"])}</b><br><small>IP فعلی: {esc(ip)}</small></div><span class="tag {" " if proxy else "off"}">{"Proxy روشن" if proxy else "DNS Only"}</span></div>' for r,ip,proxy in rows)
        body=f'''<div class="card"><h2>IP مقصد</h2><form method="post" action="/update"><input type="hidden" name="csrf" value="{s["csrf"]}"><label><input style="width:auto" type="radio" name="mode" value="server" checked> استفاده از IP عمومی همین سرور</label><br><label><input style="width:auto" type="radio" name="mode" value="manual"> وارد کردن IP به‌صورت دستی</label><input name="manual_ip" placeholder="مثلاً 203.0.113.10" inputmode="decimal"><div class="muted">در حالت خودکار، IP عمومی خروجی سرور شناسایی می‌شود.</div><p><button>بررسی و به‌روزرسانی هر سه دامنه</button></p></form></div><div class="card"><h2>رکوردهای تعریف‌شده</h2>{items}</div><div class="card"><form method="post" action="/logout"><input type="hidden" name="csrf" value="{s["csrf"]}"><button class="secondary">خروج</button></form></div>'''
        self.send(200,page("مدیریت DNS",body,query.get("result",[""])[0]))
    def do_POST(self):
        path=self.path.split("?",1)[0]
        try: f=self.form()
        except Exception as e: self.send(400,page("خطا","",str(e))); return
        sess=self.session()
        if path=="/login":
            if not sess or not hmac.compare_digest(f.get("csrf",""),sess[1]["csrf"]): self.send(400,"درخواست نامعتبر"); return
            try:
                salt=base64.b64decode(CFG["password_salt"]); expected=base64.b64decode(CFG["password_hash"])
                test=hashlib.pbkdf2_hmac("sha256",f.get("password","").encode(),salt,310000)
                if not hmac.compare_digest(test,expected): raise ValueError()
            except Exception:
                self.send(200,page("ورود",'<div class="card"><a href="/login">بازگشت به ورود</a></div>',"رمز عبور نادرست است.")); return
            sid=secrets.token_urlsafe(32); csrf=secrets.token_urlsafe(24)
            with LOCK: SESSIONS[sid]={"csrf":csrf,"ok":True,"expires":time.time()+1800}
            self.redirect("/",f"cf_session={sid}.{self.token_for(sid)}; Path=/; HttpOnly; Secure; SameSite=Strict"); return
        if not sess or not sess[1]["ok"]: self.redirect("/login"); return
        sid,s=sess
        if not hmac.compare_digest(f.get("csrf",""),s["csrf"]): self.send(400,"درخواست نامعتبر؛ صفحه را تازه‌سازی کنید."); return
        if path=="/logout":
            with LOCK: SESSIONS.pop(sid,None)
            self.redirect("/","cf_session=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Strict"); return
        if path!="/update": self.send(404,"Not found"); return
        try:
            ip=public_ip() if f.get("mode")=="server" else str(ipaddress.ip_address(f.get("manual_ip","").strip()))
            results=[]
            for r in CFG["records"]:
                try:
                    current=cf_api("GET",f'/zones/{r["zone_id"]}/dns_records/{r["record_id"]}')
                    payload={"type":current["type"],"name":current["name"],"content":ip,"ttl":current.get("ttl",1),"proxied":bool(r["proxied"])}
                    if "comment" in current: payload["comment"]=current["comment"]
                    if "tags" in current: payload["tags"]=current["tags"]
                    result=cf_api("PUT",f'/zones/{r["zone_id"]}/dns_records/{r["record_id"]}',payload)
                    results.append(r["name"]+": موفق ("+result.get("content",ip)+")")
                except Exception as e: results.append(r["name"]+": ناموفق ("+str(e)+")")
            msg="IP مقصد: "+ip+" | "+" | ".join(results)
        except Exception as e: msg="عملیات انجام نشد: "+str(e)
        self.redirect("/?result="+__import__("urllib.parse").parse.quote(msg))
    def log_request(self,code="-",size="-"):
        super().log_request(code,size)

if __name__=="__main__":
    server=http.server.ThreadingHTTPServer(("0.0.0.0",PORT),Handler)
    ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(DATA+"/cert.pem",DATA+"/key.pem")
    server.socket=ctx.wrap_socket(server.socket,server_side=True)
    print(f"Cloudflare DNS Manager listening on {PORT}",flush=True)
    server.serve_forever()
