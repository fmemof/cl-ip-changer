import os, json, time, secrets, base64, hashlib, ipaddress, urllib.request, urllib.error
from functools import wraps
from flask import Flask, request, session, redirect, url_for, render_template_string, flash

CONFIG_PATH="/etc/cf-dns-manager/config.json"
TOKEN_PATH="/etc/cf-dns-manager/token"
with open(CONFIG_PATH) as f: CFG=json.load(f)
with open(TOKEN_PATH) as f: TOKEN=f.read().strip()

app=Flask(__name__)
app.secret_key=CFG["secret_key"]
app.config.update(SESSION_COOKIE_HTTPONLY=True, SESSION_COOKIE_SECURE=True, SESSION_COOKIE_SAMESITE="Strict", PERMANENT_SESSION_LIFETIME=1800)

def api(method,path,payload=None):
    data=None if payload is None else json.dumps(payload).encode()
    req=urllib.request.Request("https://api.cloudflare.com/client/v4"+path,data=data,method=method,
        headers={"Authorization":"Bearer "+TOKEN,"Content-Type":"application/json"})
    try:
        with urllib.request.urlopen(req,timeout=20) as r: result=json.load(r)
    except urllib.error.HTTPError as e:
        try: body=json.loads(e.read().decode())
        except Exception: body={}
        msg="; ".join(x.get("message","") for x in body.get("errors",[])) or ("HTTP "+str(e.code))
        raise RuntimeError(msg)
    except Exception as e: raise RuntimeError(str(e))
    if not result.get("success"):
        raise RuntimeError("; ".join(x.get("message","Cloudflare API error") for x in result.get("errors",[])))
    return result.get("result")

def logged_in():
    return session.get("ok") is True

def auth_required(fn):
    @wraps(fn)
    def wrapped(*a,**kw):
        if not logged_in(): return redirect(url_for("login"))
        return fn(*a,**kw)
    return wrapped

def csrf():
    if not session.get("csrf"): session["csrf"]=secrets.token_urlsafe(24)
    return session["csrf"]

BASE="""
<!doctype html><html lang="fa" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Cloudflare DNS Manager</title><style>
*{box-sizing:border-box}body{margin:0;background:#101827;color:#e8eef8;font-family:Tahoma,Arial,sans-serif;line-height:1.8}
.wrap{max-width:850px;margin:35px auto;padding:18px}.card{background:#1b293b;border:1px solid #34465d;border-radius:14px;padding:22px;margin:14px 0}
h1{font-size:23px;margin:0 0 8px}h2{font-size:18px;margin:0 0 14px}.muted{color:#aab8ca;font-size:13px}
input,button{font:inherit;border-radius:8px;padding:11px 13px}input{width:100%;background:#0e1928;color:white;border:1px solid #53677f;margin:6px 0 12px}
button{border:0;background:#2878d0;color:white;cursor:pointer;font-weight:bold}button:hover{background:#368de9}.secondary{background:#40536a}
.row{display:flex;justify-content:space-between;gap:12px;align-items:center;padding:11px 0;border-bottom:1px solid #34465d}.row:last-child{border:0}
.tag{border-radius:20px;padding:2px 10px;font-size:12px;background:#284e3d;color:#a8f0c4}.off{background:#3d4652;color:#d4deea}
.notice{padding:10px 13px;background:#253b53;border-radius:8px;margin:10px 0}.error{background:#512d35}.ok{background:#204735}
a{color:#9bcaff}.actions{display:flex;gap:10px;flex-wrap:wrap}.actions button{flex:1}
small{color:#aab8ca}
</style></head><body><main class="wrap"><h1>مدیریت DNS کلادفلر</h1><div class="muted">به‌روزرسانی سه رکورد A با حفظ وضعیت Proxy</div>
{% with messages=get_flashed_messages(with_categories=true) %}{% for cat,msg in messages %}<div class="notice {{cat}}">{{msg}}</div>{% endfor %}{% endwith %}
{{body|safe}}</main></body></html>
"""

LOGIN="""
<div class="card"><h2>ورود به پنل</h2><form method="post">
<input type="hidden" name="csrf" value="{{csrf}}">
<label>رمز عبور پنل</label><input type="password" name="password" required autofocus>
<button type="submit">ورود</button></form></div>"""

HOME="""
<div class="card"><h2>IP مقصد</h2>
<form method="post" action="{{url_for('update')}}">
<input type="hidden" name="csrf" value="{{csrf}}">
<label><input style="width:auto" type="radio" name="mode" value="server" checked> استفاده از IP عمومی همین سرور</label><br>
<label><input style="width:auto" type="radio" name="mode" value="manual"> وارد کردن IP به‌صورت دستی</label>
<input name="manual_ip" placeholder="مثلاً 203.0.113.10" inputmode="decimal">
<div class="muted">در حالت خودکار، IP عمومی خروجی سرور شناسایی می‌شود. در حالت دستی، مقدار بالا استفاده می‌شود.</div>
<p><button type="submit">بررسی و به‌روزرسانی هر سه دامنه</button></p></form>
</div>
<div class="card"><h2>رکوردهای تعریف‌شده</h2>
{% for r in records %}<div class="row"><div><b>{{r.name}}</b><br><small>IP فعلی: {{r.content}}</small></div><span class="tag {{' ' if r.proxied else 'off'}}">{{'Proxy روشن' if r.proxied else 'DNS Only'}}</span></div>{% endfor %}
</div>
<div class="card"><form method="post" action="{{url_for('logout')}}"><input type="hidden" name="csrf" value="{{csrf}}"><button class="secondary" type="submit">خروج</button></form></div>
"""

def page(body,**kw): return render_template_string(BASE,body=render_template_string(body,**kw))

@app.before_request
def csrf_check():
    if request.method=="POST":
        sent=request.form.get("csrf","")
        if not session.get("csrf") or not secrets.compare_digest(sent,session["csrf"]):
            return "درخواست نامعتبر است؛ صفحه را تازه‌سازی کنید.",400

@app.route("/login",methods=["GET","POST"])
def login():
    if request.method=="POST":
        salt=base64.b64decode(CFG["password_salt"])
        test=hashlib.pbkdf2_hmac("sha256",request.form.get("password","").encode(),salt,310000)
        expected=base64.b64decode(CFG["password_hash"])
        if secrets.compare_digest(test,expected):
            session.clear(); session["ok"]=True; session["csrf"]=secrets.token_urlsafe(24); session.permanent=True
            return redirect(url_for("home"))
        flash("رمز عبور نادرست است.","error")
    return page(LOGIN,csrf=csrf())

@app.route("/")
@auth_required
def home():
    rows=[]
    for r in CFG["records"]:
        try:
            rec=api("GET",f'/zones/{r["zone_id"]}/dns_records/{r["record_id"]}')
            rows.append({**r,"content":rec.get("content","نامشخص"),"proxied":bool(rec.get("proxied"))})
        except Exception as e: rows.append({**r,"content":"خطا در خواندن رکورد: "+str(e)})
    return page(HOME,csrf=csrf(),records=rows)

def public_ip():
    last=None
    for url in ("https://api.ipify.org","https://icanhazip.com"):
        try:
            with urllib.request.urlopen(url,timeout=8) as r: value=r.read().decode().strip()
            return str(ipaddress.ip_address(value))
        except Exception as e: last=e
    raise RuntimeError("تشخیص IP عمومی ناموفق بود: "+str(last))

@app.route("/update",methods=["POST"])
@auth_required
def update():
    try:
        if request.form.get("mode")=="server": ip=public_ip()
        else: ip=str(ipaddress.ip_address(request.form.get("manual_ip","").strip()))
        results=[]
        for r in CFG["records"]:
            try:
                # Cloudflare updates DNS records with PUT; preserve existing record metadata.
                current=api("GET",f'/zones/{r["zone_id"]}/dns_records/{r["record_id"]}')
                payload={"type":current["type"],"name":current["name"],"content":ip,
                         "ttl":current.get("ttl",1),"proxied":bool(r["proxied"])}
                if "comment" in current: payload["comment"]=current["comment"]
                if "tags" in current: payload["tags"]=current["tags"]
                result=api("PUT",f'/zones/{r["zone_id"]}/dns_records/{r["record_id"]}',payload)
                results.append(r["name"]+": موفق ("+result.get("content",ip)+")")
            except Exception as e: results.append(r["name"]+": ناموفق ("+str(e)+")")
        flash("IP مقصد: "+ip+" | "+" | ".join(results),"ok" if all("موفق" in x for x in results) else "error")
    except Exception as e: flash("عملیات انجام نشد: "+str(e),"error")
    return redirect(url_for("home"))

@app.route("/logout",methods=["POST"])
@auth_required
def logout():
    session.clear()
    return redirect(url_for("login"))

