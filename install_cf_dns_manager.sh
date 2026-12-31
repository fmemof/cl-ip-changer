#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR="/opt/cf-dns-manager"
ETC_DIR="/etc/cf-dns-manager"
SERVICE="cf-dns-manager"
DEFAULT_PORT=18765

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo bash install_cf_dns_manager.sh"
  exit 1
fi

if ! command -v apt-get >/dev/null 2>&1; then
  echo "This installer supports Ubuntu/Debian systems with apt."
  exit 1
fi

echo "=== Cloudflare DNS Manager installer ==="
echo "Important: revoke the token previously pasted into chat. Create a NEW token."
echo "Required permissions: Zone:Read and DNS:Edit, restricted to alborzmalas.com and iranmalas.com."
echo

read -r -s -p "Paste the NEW Cloudflare API token (input hidden): " CF_TOKEN
echo
if [[ -z "$CF_TOKEN" ]]; then echo "Token cannot be empty."; exit 1; fi

read -r -s -p "Choose a strong password for the web panel: " PANEL_PASSWORD
echo
read -r -s -p "Repeat panel password: " PANEL_PASSWORD2
echo
if [[ "$PANEL_PASSWORD" != "$PANEL_PASSWORD2" || ${#PANEL_PASSWORD} -lt 12 ]]; then
  echo "Passwords must match and be at least 12 characters."
  exit 1
fi

echo "Installing system packages..."
apt-get update -y
DEBIAN_FRONTEND=noninteractive apt-get install -y python3 python3-flask python3-gunicorn iproute2 openssl curl ca-certificates

# Pick an unused TCP port, preferring 18765. This is a point-in-time check;
# systemd will still fail safely if another process grabs it before startup.
PORT=""
for candidate in $(seq "$DEFAULT_PORT" 18865); do
  if ! ss -H -ltn "sport = :$candidate" 2>/dev/null | grep -q .; then
    PORT="$candidate"
    break
  fi
done
if [[ -z "$PORT" ]]; then
  echo "No free TCP port found in 18765-18865."
  exit 1
fi

export PORT
echo "Selected TCP port: $PORT"
echo "Discovering Cloudflare zones and the three existing A records..."

export CF_TOKEN
python3 - <<'PY'
import json, os, sys, urllib.request, urllib.error
token=os.environ["CF_TOKEN"]
headers={"Authorization":"Bearer "+token,"Content-Type":"application/json"}
def get(path):
    req=urllib.request.Request("https://api.cloudflare.com/client/v4"+path,headers=headers)
    try:
        with urllib.request.urlopen(req,timeout=20) as r: data=json.load(r)
    except Exception as e:
        print("Cloudflare API request failed:",e); sys.exit(1)
    if not data.get("success"):
        print("Cloudflare API rejected the request:",json.dumps(data.get("errors",[]),ensure_ascii=False)); sys.exit(1)
    return data["result"]
zones={}
for root in ("alborzmalas.com","iranmalas.com"):
    rows=get("/zones?name="+root+"&status=active")
    if not rows:
        print("Active zone not found:",root); sys.exit(1)
    zones[root]=rows[0]["id"]
targets=[
 ("w.alborzmalas.com",True),
 ("mehrdad.iranmalas.com",False),
 ("mehrdad.alborzmalas.com",False),
]
records=[]
for fqdn,proxy in targets:
    root="iranmalas.com" if fqdn.endswith(".iranmalas.com") else "alborzmalas.com"
    rows=get("/zones/"+zones[root]+"/dns_records?type=A&name="+fqdn)
    if not rows:
        print("A record not found:",fqdn)
        print("Create this A record in Cloudflare first, then rerun the installer.")
        sys.exit(1)
    if len(rows)>1:
        print("More than one A record found for",fqdn,". Resolve duplicates first.")
        sys.exit(1)
    rec=rows[0]
    records.append({"name":fqdn,"zone_id":zones[root],"record_id":rec["id"],"proxied":proxy})
with open("/tmp/cf-dns-discovery.json","w") as f: json.dump(records,f)
print("Found all three A records.")
for x in records: print(" -",x["name"],"proxy="+str(x["proxied"]))
PY

mkdir -p "$APP_DIR" "$ETC_DIR"
if ! id cf-dns-manager >/dev/null 2>&1; then
  useradd --system --home "$APP_DIR" --shell /usr/sbin/nologin cf-dns-manager
fi

# Hash the panel password; the API token is stored separately in a root-owned,
# service-readable file. Both files are kept outside the web root.
export PANEL_PASSWORD
python3 - <<'PY'
import os, json, secrets, hashlib, base64
password=os.environ["PANEL_PASSWORD"].encode()
salt=secrets.token_bytes(16)
digest=hashlib.pbkdf2_hmac("sha256",password,salt,310000)
cfg={
 "port": int(os.environ["PORT"]),
 "password_salt": base64.b64encode(salt).decode(),
 "password_hash": base64.b64encode(digest).decode(),
 "secret_key": secrets.token_urlsafe(48),
 "records": json.load(open("/tmp/cf-dns-discovery.json"))
}
json.dump(cfg,open("/etc/cf-dns-manager/config.json","w"),indent=2)
open("/etc/cf-dns-manager/token","w").write(os.environ["CF_TOKEN"]+"\n")
PY

chown root:cf-dns-manager "$ETC_DIR/token"
chmod 0640 "$ETC_DIR/token"
chown -R root:root "$APP_DIR"
chmod 0755 "$APP_DIR"

cat > "$APP_DIR/app.py" <<'PY'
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
                # PATCH changes only content and proxied, preserving the other record settings.
                result=api("PATCH",f'/zones/{r["zone_id"]}/dns_records/{r["record_id"]}',
                           {"content":ip,"proxied":bool(r["proxied"])})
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

PY

# Make application readable by service account, while secrets remain group-readable only.
chown -R root:cf-dns-manager "$APP_DIR"
chmod 0750 "$APP_DIR"
chmod 0640 "$APP_DIR/app.py"

# Self-signed TLS certificate. Browser warning is expected; access via SSH tunnel
# is the safer option, especially if this panel is not behind a trusted reverse proxy.
if [[ ! -f "$ETC_DIR/key.pem" ]]; then
  openssl req -x509 -nodes -newkey rsa:3072 -days 825 \
    -keyout "$ETC_DIR/key.pem" -out "$ETC_DIR/cert.pem" \
    -subj "/CN=Cloudflare-DNS-Manager" >/dev/null 2>&1
fi
chown root:cf-dns-manager "$ETC_DIR/key.pem" "$ETC_DIR/cert.pem"
chmod 0640 "$ETC_DIR/key.pem"
chmod 0644 "$ETC_DIR/cert.pem"

cat > "/etc/systemd/system/${SERVICE}.service" <<EOF
[Unit]
Description=Cloudflare DNS Manager Web Panel
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=cf-dns-manager
Group=cf-dns-manager
WorkingDirectory=${APP_DIR}
ExecStart=/usr/bin/gunicorn --workers 2 --bind 0.0.0.0:${PORT} --certfile ${ETC_DIR}/cert.pem --keyfile ${ETC_DIR}/key.pem app:app
Restart=on-failure
RestartSec=3
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadOnlyPaths=${ETC_DIR}
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
UMask=0077

[Install]
WantedBy=multi-user.target
EOF

# Open only the selected panel TCP port if UFW is active.
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
  ufw allow "${PORT}/tcp" comment "Cloudflare DNS Manager" >/dev/null
fi

systemctl daemon-reload
systemctl enable --now "$SERVICE"
rm -f /tmp/cf-dns-discovery.json

SERVER_IP="$(curl -4fsS --max-time 8 https://api.ipify.org 2>/dev/null || true)"
echo
echo "Installation completed."
echo "Panel URL: https://${SERVER_IP:-SERVER-IP}:${PORT}/"
echo "Panel port: ${PORT}/tcp"
echo "The browser will warn about the self-signed certificate; verify the URL and continue only if this is your server."
echo "For safer access, use an SSH tunnel: ssh -L ${PORT}:127.0.0.1:${PORT} USER@SERVER"
echo "Then open https://127.0.0.1:${PORT}/"
echo
echo "Service status: systemctl status ${SERVICE}"
echo "Logs: journalctl -u ${SERVICE} -f"
echo "Config and token are stored under ${ETC_DIR} with restricted permissions."
