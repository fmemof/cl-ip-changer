#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR="/opt/cf-dns-manager"
DATA_DIR="/etc/cf-dns-manager"
SERVICE="cf-dns-manager"
SERVICE_USER="cf-dns-manager"
RAW="https://raw.githubusercontent.com/fmemof/cl-ip-changer/main"
DEFAULT_PORT=18765

if [[ $EUID -ne 0 ]]; then echo "Run as root: bash install.sh"; exit 1; fi
for bin in curl python3 openssl systemctl; do
  command -v "$bin" >/dev/null 2>&1 || { echo "Missing required command: $bin"; exit 1; }
done
[[ -r /dev/tty ]] || { echo "Run from an interactive terminal."; exit 1; }

install -d -m 0750 "$DATA_DIR" "$APP_DIR"
exec 3</dev/tty

if [[ -s "$DATA_DIR/token" ]]; then
  echo "Using the Cloudflare token already saved on this server."
else
  echo "Required token permissions: Zone:Read + DNS:Edit, limited to alborzmalas.com and iranmalas.com."
  read -r -s -p "Cloudflare API token (hidden): " CF_TOKEN <&3; printf '\n'
  [[ -n "$CF_TOKEN" ]] || { echo "Token cannot be empty."; exit 1; }
  (umask 077; printf '%s\n' "$CF_TOKEN" > "$DATA_DIR/token")
  echo "Token saved securely."
fi

PASSWORD_CONFIGURED="$(python3 -c 'import json,os,sys; p=sys.argv[1]; c=json.load(open(p)) if os.path.exists(p) else {}; print("yes" if all(c.get(k) for k in ("password_salt","password_hash","secret_key")) else "no")' "$DATA_DIR/config.json" 2>/dev/null || echo no)"
if [[ "$PASSWORD_CONFIGURED" == "yes" ]]; then
  echo "Panel password already configured; keeping it."
else
  read -r -s -p "Choose panel password (at least 12 characters): " PANEL_PASSWORD <&3; printf '\n'
  read -r -s -p "Repeat panel password: " PANEL_PASSWORD2 <&3; printf '\n'
  [[ "$PANEL_PASSWORD" == "$PANEL_PASSWORD2" && ${#PANEL_PASSWORD} -ge 12 ]] || { echo "Passwords must match and be at least 12 characters."; exit 1; }
  export PANEL_PASSWORD
  python3 - "$DATA_DIR/config.json" <<'PY'
import os,json,sys,secrets,hashlib,base64
p=sys.argv[1]
try: cfg=json.load(open(p))
except Exception: cfg={}
salt=secrets.token_bytes(16)
digest=hashlib.pbkdf2_hmac("sha256",os.environ["PANEL_PASSWORD"].encode(),salt,310000)
cfg.update({"password_salt":base64.b64encode(salt).decode(),"password_hash":base64.b64encode(digest).decode(),"secret_key":cfg.get("secret_key") or secrets.token_urlsafe(48)})
with open(p,"w") as f: json.dump(cfg,f,indent=2)
PY
  unset PANEL_PASSWORD PANEL_PASSWORD2
  chmod 0640 "$DATA_DIR/config.json"
  echo "Panel password hash saved."
fi
exec 3<&-

# Python virtual environments avoid modifying Ubuntu's system Python packages.
python3 -m venv "$APP_DIR/venv" || {
  echo "Could not create a Python virtual environment."
  echo "Check that the python3-venv package is installed, then rerun this installer."
  exit 1
}
"$APP_DIR/venv/bin/python" -m pip install --upgrade pip
"$APP_DIR/venv/bin/pip" install "Flask==3.1.1" "gunicorn==23.0.0"

command -v ss >/dev/null 2>&1 || { echo "Missing ss command (provided by iproute2)."; exit 1; }
PORT=""
for p in $(seq "$DEFAULT_PORT" 18865); do
  if ! ss -H -ltn "sport = :$p" 2>/dev/null | grep -q .; then PORT="$p"; break; fi
done
[[ -n "$PORT" ]] || { echo "No free TCP port in 18765-18865."; exit 1; }
export PORT

python3 - <<'PY'
import os,json,sys,urllib.request,urllib.parse
token=open("/etc/cf-dns-manager/token").read().strip()
headers={"Authorization":"Bearer "+token,"Content-Type":"application/json"}
def get(path):
 req=urllib.request.Request("https://api.cloudflare.com/client/v4"+path,headers=headers)
 try:
  with urllib.request.urlopen(req,timeout=20) as r: data=json.load(r)
 except Exception as e: print("Cloudflare API request failed:",e); sys.exit(1)
 if not data.get("success"): print("Cloudflare API rejected request:",json.dumps(data.get("errors",[]))); sys.exit(1)
 return data["result"]
zones={}
for root in ("alborzmalas.com","iranmalas.com"):
 rows=get("/zones?name="+urllib.parse.quote(root)+"&status=active")
 if len(rows)!=1: print("Expected one active zone:",root); sys.exit(1)
 zones[root]=rows[0]["id"]
targets=[("w.alborzmalas.com",True),("mehrdad.iranmalas.com",False),("mehrdad.alborzmalas.com",False)]
records=[]
for name,proxy in targets:
 root="iranmalas.com" if name.endswith(".iranmalas.com") else "alborzmalas.com"
 rows=get("/zones/"+zones[root]+"/dns_records?type=A&name="+urllib.parse.quote(name))
 if len(rows)!=1: print("Expected exactly one A record for",name,"; found",len(rows)); sys.exit(1)
 records.append({"name":name,"zone_id":zones[root],"record_id":rows[0]["id"],"proxied":proxy})
path="/etc/cf-dns-manager/config.json"
try: cfg=json.load(open(path))
except Exception: cfg={}
cfg.update({"port":int(os.environ["PORT"]),"records":records})
with open(path,"w") as f: json.dump(cfg,f,indent=2)
print("Cloudflare access verified; all three A records found.")
PY

curl -fsSL "$RAW/app.py" -o "$APP_DIR/app.py"
"$APP_DIR/venv/bin/python" -m py_compile "$APP_DIR/app.py"

if ! id "$SERVICE_USER" >/dev/null 2>&1; then
  useradd --system --home-dir "$APP_DIR" --shell /usr/sbin/nologin "$SERVICE_USER"
fi
if [[ ! -f "$DATA_DIR/key.pem" || ! -f "$DATA_DIR/cert.pem" ]]; then
  openssl req -x509 -nodes -newkey rsa:3072 -days 825 -keyout "$DATA_DIR/key.pem" -out "$DATA_DIR/cert.pem" -subj "/CN=Cloudflare-DNS-Manager" >/dev/null 2>&1
fi

chown -R root:root "$APP_DIR"
chmod 0755 "$APP_DIR"
chown -R "$SERVICE_USER:$SERVICE_USER" "$DATA_DIR"
chmod 0750 "$DATA_DIR"
chmod 0640 "$DATA_DIR/config.json" "$DATA_DIR/token" "$DATA_DIR/key.pem"
chmod 0644 "$DATA_DIR/cert.pem"

cat > "/etc/systemd/system/$SERVICE.service" <<EOF
[Unit]
Description=Cloudflare DNS Manager web panel
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$SERVICE_USER
Group=$SERVICE_USER
WorkingDirectory=$APP_DIR
Environment=PYTHONUNBUFFERED=1
ExecStart=$APP_DIR/venv/bin/gunicorn --workers 2 --bind 0.0.0.0:$PORT --certfile $DATA_DIR/cert.pem --keyfile $DATA_DIR/key.pem app:app
Restart=always
RestartSec=3
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadOnlyPaths=$DATA_DIR
ReadWritePaths=$APP_DIR

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now "$SERVICE"
sleep 2
if ! systemctl is-active --quiet "$SERVICE"; then
  echo "Service failed to start. Recent logs:"
  journalctl -u "$SERVICE" -n 40 --no-pager
  exit 1
fi

if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
  ufw allow "$PORT/tcp" comment "Cloudflare DNS Manager"
fi
SERVER_IP="$(curl -4fsS --max-time 8 https://api.ipify.org 2>/dev/null || true)"
echo
echo "Installation completed successfully."
echo "Panel URL: https://${SERVER_IP:-SERVER-IP}:$PORT/"
echo "Self-signed certificate warning in browser is expected."
echo "Private access: ssh -L $PORT:127.0.0.1:$PORT USER@SERVER_IP"
echo "Service status: systemctl status $SERVICE"
echo "Logs: journalctl -u $SERVICE -f"
echo "Credentials remain in $DATA_DIR."
