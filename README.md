


## 1. Requirements

- Docker Desktop (or Docker Engine) with Docker Compose v2
- ~4 GB free RAM, ~5 GB disk
- Works on macOS (Intel/Apple Silicon), Linux, and Windows with WSL2

## 2. Start the stack

First, unzip the folder and commit it as a baseline (you'll push this repo to GitHub when you submit, see section 5) **before changing anything**, so each fix shows up as its own commit:

```bash
git init && git add -A && git commit -m "baseline"
```

Then start the stack:

```bash
docker compose up -d --build
docker compose logs -f setup      # wait until you see "[setup] done"
```

The first start takes about 5–10 minutes, mostly downloading ~1 GB of images; then the database seeds ~2M demo orders and WordPress installs. Later starts (including after `docker compose down -v`) take under a minute.

| What | URL / access |
|---|---|
| WordPress site | https://localhost:8443 (self-signed certificate, accept the browser warning) |
| WordPress admin | https://localhost:8443/wp-admin (user `admin`, password `admin-pass-2026`) |
| SaaS app (Next.js) | https://localhost:8443/app |
| S3 console (MinIO) | http://localhost:9001 |
| Backup job | `docker compose run --rm backup` |


