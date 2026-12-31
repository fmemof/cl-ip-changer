# Cloudflare DNS Manager (Docker)

A small HTTPS web panel for updating the A-record IP of:
- `w.alborzmalas.com` (Proxy ON)
- `mehrdad.iranmalas.com` (DNS Only)
- `mehrdad.alborzmalas.com` (DNS Only)

All three records are updated to one IP. Proxy state is explicitly preserved to the configured value.

## Install

On a supported Ubuntu/Debian server with Docker Engine and the Docker Compose plugin installed:

```bash
curl -fsSL https://raw.githubusercontent.com/fmemof/cl-ip-changer/main/install.sh | sudo bash
```

The installer builds the image locally; it does not download an application image from a registry. It stores the Cloudflare token, password hash, configuration and self-signed TLS certificate in `/etc/cf-dns-manager`.

Required Cloudflare token permissions:
- Zone:Read
- DNS:Edit
- Limit the token to the `alborzmalas.com` and `iranmalas.com` zones.

The browser will warn about the self-signed certificate. Prefer an SSH tunnel for private access:

```bash
ssh -L 18765:127.0.0.1:18765 USER@SERVER_IP
```

Then open `https://127.0.0.1:18765/`.

## Operations

```bash
cd /opt/cf-dns-manager
docker compose ps
docker compose logs -f
docker compose restart
```

Configuration and secrets are outside the container and survive rebuilds/restarts.
