# Cloudflare DNS Manager (native systemd install)

A small HTTPS web panel for updating the A-record IP of:
- `w.alborzmalas.com` (Proxy ON)
- `mehrdad.iranmalas.com` (DNS Only)
- `mehrdad.alborzmalas.com` (DNS Only)

All three records are updated to one IP. Proxy state is explicitly set to the configured value.

## Install

On Ubuntu with Python 3, `python3-venv`, curl, OpenSSL and systemd:

```bash
curl -fsSL "https://raw.githubusercontent.com/fmemof/cl-ip-changer/main/install.sh?nocache=$(date +%s)" -o /root/cf-dns-manager-install.sh
bash -n /root/cf-dns-manager-install.sh && bash /root/cf-dns-manager-install.sh
```

The installer does not require Docker or Docker Compose. It creates an isolated Python virtual environment in `/opt/cf-dns-manager/venv`, installs the app dependencies there, and runs Gunicorn as a dedicated unprivileged system user under systemd.

The Cloudflare token, password hash, configuration and self-signed TLS certificate are stored in `/etc/cf-dns-manager`. Existing token and password are reused on subsequent runs.

Required Cloudflare token permissions:
- Zone:Read
- DNS:Edit
- Limit the token to the `alborzmalas.com` and `iranmalas.com` zones.

The browser will warn about the self-signed certificate. Prefer an SSH tunnel for private access:

```bash
ssh -L 18765:127.0.0.1:18765 USER@SERVER_IP
```

Then open `https://127.0.0.1:18765/` (use the actual port printed by the installer if it differs).

## Operations

```bash
systemctl status cf-dns-manager
journalctl -u cf-dns-manager -f
systemctl restart cf-dns-manager
systemctl stop cf-dns-manager
```

Application files are in `/opt/cf-dns-manager`; secrets and configuration are in `/etc/cf-dns-manager`.
