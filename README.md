# Cloudflare DNS Updater (terminal edition)

A command-line tool that detects the server's public IP, displays the three configured DNS A records, and asks for confirmation before changing them.

Records:
- `w.alborzmalas.com` — Proxy ON
- `mehrdad.iranmalas.com` — DNS Only
- `mehrdad.alborzmalas.com` — DNS Only

All three records are set to the same detected public IP. No change is made unless the operator confirms.

## Install / update

On Ubuntu with Python 3, curl, and systemd:

```bash
curl -fL "https://raw.githubusercontent.com/fmemof/cl-ip-changer/main/install.sh?nocache=$(date +%s)" -o /root/cf-dns-manager-install.sh
bash -n /root/cf-dns-manager-install.sh && bash /root/cf-dns-manager-install.sh
```

The installer reuses the saved Cloudflare API token, verifies access to both zones and all three records, installs the command `cf-dns-manager`, and disables/removes the old web-panel service if present. It preserves the token and DNS configuration.

Run it whenever needed:

```bash
cf-dns-manager
```

The tool prints the server's public IP and each record's current and proposed IP, then asks `ادامه بدهم؟ [y/N]`. Any answer other than yes cancels without changing DNS.

No Docker, pip, venv, Flask, Gunicorn, web server, open inbound port, or third-party Python packages are needed. Only Python's standard library is used.

Required Cloudflare token permissions:
- Zone:Read
- DNS:Edit
- Limit the token to `alborzmalas.com` and `iranmalas.com`

Token and configuration are stored in `/etc/cf-dns-manager`. The token is not printed.
