#!/usr/bin/env bash
set -Eeuo pipefail

echo "Cloudflare DNS updater - terminal edition"

APP_DIR="/opt/cf-dns-manager"
DATA_DIR="/etc/cf-dns-manager"
SERVICE="cf-dns-manager"
RAW="https://raw.githubusercontent.com/fmemof/cl-ip-changer/main"

if [[ $EUID -ne 0 ]]; then echo "Run as root."; exit 1; fi
for bin in curl python3 systemctl; do
  command -v "$bin" >/dev/null 2>&1 || { echo "Missing required command: $bin"; exit 1; }
done
[[ -r /dev/tty ]] || { echo "Run from an interactive terminal."; exit 1; }

install -d -m 0750 "$DATA_DIR" "$APP_DIR"
exec 3</dev/tty
if [[ -s "$DATA_DIR/token" ]]; then
  echo "Using the Cloudflare token already saved on this server."
else
  echo "Token permissions required: Zone:Read + DNS:Edit for alborzmalas.com and iranmalas.com."
  read -r -s -p "Cloudflare API token (hidden): " CF_TOKEN <&3; printf '\n'
  [[ -n "$CF_TOKEN" ]] || { echo "Token cannot be empty."; exit 1; }
  (umask 077; printf '%s\n' "$CF_TOKEN" > "$DATA_DIR/token")
fi
exec 3<&-

python3 - <<'PY'
import json,sys,urllib.request,urllib.parse
token=open("/etc/cf-dns-manager/token").read().strip()
headers={"Authorization":"Bearer "+token,"Content-Type":"application/json"}
def get(path):
 req=urllib.request.Request("https://api.cloudflare.com/client/v4"+path,headers=headers)
 try:
  with urllib.request.urlopen(req,timeout=20) as r: data=json.load(r)
 except Exception as e: print("Cloudflare API request failed:",e); sys.exit(1)
 if not data.get("success"):
  print("Cloudflare API rejected request:",json.dumps(data.get("errors",[]))); sys.exit(1)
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
 if len(rows)!=1:
  print("Expected exactly one A record for",name,"; found",len(rows)); sys.exit(1)
 records.append({"name":name,"zone_id":zones[root],"record_id":rows[0]["id"],"proxied":proxy})
path="/etc/cf-dns-manager/config.json"
try: cfg=json.load(open(path))
except Exception: cfg={}
cfg["records"]=records
with open(path,"w") as f: json.dump(cfg,f,indent=2)
print("Cloudflare token verified; all three DNS records found.")
PY

curl -fsSL "$RAW/cli.py" -o "$APP_DIR/cli.py"
python3 -m py_compile "$APP_DIR/cli.py"
chmod 0755 "$APP_DIR" "$APP_DIR/cli.py"
chown -R root:root "$APP_DIR" "$DATA_DIR"
chmod 0750 "$DATA_DIR"
chmod 0600 "$DATA_DIR/token" "$DATA_DIR/config.json"

# Stop and remove the previous web panel, if this server had it installed.
if systemctl list-unit-files "$SERVICE.service" --no-legend 2>/dev/null | grep -q "$SERVICE.service"; then
  systemctl disable --now "$SERVICE" 2>/dev/null || true
fi
rm -f "/etc/systemd/system/$SERVICE.service" "$APP_DIR/app.py" "$DATA_DIR/key.pem" "$DATA_DIR/cert.pem"
systemctl daemon-reload

cat > /usr/local/bin/cf-dns-manager <<'EOF'
#!/usr/bin/env bash
exec /usr/bin/python3 /opt/cf-dns-manager/cli.py "$@"
EOF
chmod 0755 /usr/local/bin/cf-dns-manager

echo
echo "Installation completed."
echo "Run the terminal updater with: cf-dns-manager"
echo "It will detect this server's public IP, show all three records, and ask before changing anything."
echo "No web panel, open port, Docker, pip, or Python packages are used."
