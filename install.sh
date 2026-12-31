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
echo "Use a NEW Cloudflare API token. Do not paste the token into chat."
echo "Required: Zone:Read + DNS:Edit, limited to alborzmalas.com and iranmalas.com."
# The installer is commonly piped into bash, so read secrets directly from
# the controlling terminal rather than stdin (which contains the script).
if [[ ! -r /dev/tty ]]; then
  echo "An interactive terminal is required to enter the Cloudflare token and panel password."
  exit 1
fi
exec 3</dev/tty
CF_TOKEN=""
PANEL_PASSWORD=""
PANEL_PASSWORD2=""
read -r -s -p "Cloudflare API token (hidden): " CF_TOKEN <&3
printf '\\n'
[[ -n "$CF_TOKEN" ]] || { echo "Token is required."; exit 1; }
read -r -s -p "Panel password (minimum 12 characters): " PANEL_PASSWORD <&3
printf '\\n'
read -r -s -p "Repeat panel password: " PANEL_PASSWORD2 <&3
printf '\\n'
[[ "$PANEL_PASSWORD" == "$PANEL_PASSWORD2" && ${#PANEL_PASSWORD} -ge 12 ]] || { echo "Passwords must match and be at least 12 characters."; exit 1; }
exec 3<&-

for bin in python3 openssl; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    echo "Missing prerequisite: $bin. Install it first, then rerun this script."
    exit 1
  fi
done

if ! command -v docker >/dev/null 2>&1; then
  echo "Docker Engine is not installed."
  echo "Install Docker first using the official instructions: https://docs.docker.com/engine/install/ubuntu/"
  echo "Then rerun this installer. No Python/Flask packages are installed on the host."
  exit 1
fi
if ! docker compose version >/dev/null 2>&1; then
  echo "Docker Compose plugin is missing. Install docker-compose-plugin, then rerun."
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "Docker daemon is not running or current permissions are insufficient."
  exit 1
fi

PORT=""
for p in $(seq "$DEFAULT_PORT" 18865); do
  if ! (echo >/dev/tcp/127.0.0.1/$p) >/dev/null 2>&1; then PORT="$p"; break; fi
done
[[ -n "$PORT" ]] || { echo "No free TCP port in 18765-18865."; exit 1; }

export CF_TOKEN PANEL_PASSWORD PORT
python3 - <<'PY'
import os,json,sys,urllib.request,urllib.parse,secrets,hashlib,base64
token=os.environ["CF_TOKEN"]
headers={"Authorization":"Bearer "+token,"Content-Type":"application/json"}
def get(path):
    req=urllib.request.Request("https://api.cloudflare.com/client/v4"+path,headers=headers)
    try:
        with urllib.request.urlopen(req,timeout=20) as r: data=json.load(r)
    except Exception as e:
        print("Cloudflare API request failed:",e); sys.exit(1)
    if not data.get("success"):
        print("Cloudflare API error:",json.dumps(data.get("errors",[]),ensure_ascii=False)); sys.exit(1)
    return data["result"]
zones={}
for root in ("alborzmalas.com","iranmalas.com"):
    rows=get("/zones?name="+urllib.parse.quote(root)+"&status=active")
    if not rows: print("Zone not found:",root); sys.exit(1)
    zones[root]=rows[0]["id"]
targets=[("w.alborzmalas.com",True),("mehrdad.iranmalas.com",False),("mehrdad.alborzmalas.com",False)]
records=[]
for name,proxy in targets:
    root="iranmalas.com" if name.endswith(".iranmalas.com") else "alborzmalas.com"
    rows=get("/zones/"+zones[root]+"/dns_records?type=A&name="+urllib.parse.quote(name))
    if len(rows)!=1:
        print("Expected exactly one A record for",name,"; found",len(rows)); sys.exit(1)
    records.append({"name":name,"zone_id":zones[root],"record_id":rows[0]["id"],"proxied":proxy})
salt=secrets.token_bytes(16)
digest=hashlib.pbkdf2_hmac("sha256",os.environ["PANEL_PASSWORD"].encode(),salt,310000)
cfg={"port":int(os.environ["PORT"]),"password_salt":base64.b64encode(salt).decode(),
     "password_hash":base64.b64encode(digest).decode(),"secret_key":secrets.token_urlsafe(48),"records":records}
os.makedirs("/etc/cf-dns-manager",exist_ok=True)
with open("/etc/cf-dns-manager/config.json","w") as f: json.dump(cfg,f,indent=2)
with open("/etc/cf-dns-manager/token","w") as f: f.write(token+"\n")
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
