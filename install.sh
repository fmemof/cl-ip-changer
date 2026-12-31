#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR="/opt/cf-dns-manager"
DATA_DIR="/etc/cf-dns-manager"
REPO_RAW="https://raw.githubusercontent.com/fmemof/cl-ip-changer/main"
DEFAULT_PORT=18765

if [[ $EUID -ne 0 ]]; then echo "Run: sudo bash install.sh"; exit 1; fi
if ! command -v curl >/dev/null 2>&1; then
  echo "curl is required. Install it first: apt-get install -y curl ca-certificates"
  exit 1
fi

echo "=== Cloudflare DNS Manager (Docker) ==="
echo "Saved credentials will be reused on subsequent runs."
echo "Required Cloudflare permissions: Zone:Read + DNS:Edit, restricted to alborzmalas.com and iranmalas.com."

install -d -m 0750 "$DATA_DIR"
if [[ ! -r /dev/tty ]]; then echo "Interactive terminal required; download the script and run it directly."; exit 1; fi
exec 3</dev/tty

if [[ -s "$DATA_DIR/token" ]]; then
  CF_TOKEN="$(cat "$DATA_DIR/token")"
  echo "Saved Cloudflare token found; not asking again."
else
  read -r -s -p "Cloudflare API token (hidden): " CF_TOKEN <&3; printf '\n'
  [[ -n "$CF_TOKEN" ]] || { echo "Token is required."; exit 1; }
  (umask 077; printf '%s\n' "$CF_TOKEN" > "$DATA_DIR/token")
  echo "Token saved in $DATA_DIR/token."
fi

if python3 - "$DATA_DIR/config.json" <<'PY'
import json,sys
try:
 c=json.load(open(sys.argv[1])); ok=all(c.get(k) for k in ("password_salt","password_hash","secret_key"))
except Exception: ok=False
sys.exit(0 if ok else 1)
PY
then
  echo "Saved panel password found; not asking again."
else
  read -r -s -p "Panel password (minimum 12 characters): " PANEL_PASSWORD <&3; printf '\n'
  read -r -s -p "Repeat panel password: " PANEL_PASSWORD2 <&3; printf '\n'
  [[ "$PANEL_PASSWORD" == "$PANEL_PASSWORD2" && ${#PANEL_PASSWORD} -ge 12 ]] || { echo "Passwords must match and be at least 12 characters."; exit 1; }
  export PANEL_PASSWORD
  python3 - "$DATA_DIR/config.json" <<'PY'
import os,json,sys,secrets,hashlib,base64
p=sys.argv[1]
try: c=json.load(open(p))
except Exception: c={}
cfg=json.load(open("/etc/cf-dns-manager/config.json"))
cfg.update({"port":int(os.environ["PORT"]),"records":records})
with open("/etc/cf-dns-manager/config.json","w") as f: json.dump(cfg,f,indent=2)
print("Cloudflare zones and all three records verified.")
PY

install -d -m 0750 "$APP_DIR" "$DATA_DIR"
chown root:10001 "$DATA_DIR" "$DATA_DIR/config.json" "$DATA_DIR/token"
chmod 0750 "$DATA_DIR"
chmod 0640 "$DATA_DIR/config.json" "$DATA_DIR/token"
if [[ ! -f "$DATA_DIR/key.pem" ]]; then
  openssl req -x509 -nodes -newkey rsa:3072 -days 825 -keyout "$DATA_DIR/key.pem" -out "$DATA_DIR/cert.pem" -subj "/CN=Cloudflare-DNS-Manager" >/dev/null 2>&1
fi
chown root:10001 "$DATA_DIR/key.pem" "$DATA_DIR/cert.pem"
chmod 0640 "$DATA_DIR/key.pem"; chmod 0644 "$DATA_DIR/cert.pem"

for f in Dockerfile docker-compose.yml app.py; do
  curl -fsSL "$REPO_RAW/$f" -o "$APP_DIR/$f"
done
cat > "$APP_DIR/.env" <<EOF
PORT=$PORT
EOF
chmod 0640 "$APP_DIR/.env"
cd "$APP_DIR"
docker compose build --pull
docker compose up -d
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then ufw allow "$PORT/tcp" comment "Cloudflare DNS Manager"; fi

SERVER_IP="$(curl -4fsS --max-time 8 https://api.ipify.org 2>/dev/null || true)"
echo
echo "Installation complete."
echo "Panel: https://${SERVER_IP:-SERVER-IP}:$PORT/"
echo "Selected port: $PORT"
echo "Self-signed TLS warning in browser is expected."
echo "Safer private access: ssh -L $PORT:127.0.0.1:$PORT USER@SERVER_IP"
echo "Then open https://127.0.0.1:$PORT/"
echo "Logs: cd $APP_DIR && docker compose logs -f"
