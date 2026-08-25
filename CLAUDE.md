# LiteLLM Proxy

LiteLLM proxy for Claude Code — routes Anthropic API calls to alternative providers with token rotation and request transformation.

## Project Structure

```
config.yaml.example       # Reference config — copy to config.yaml
.env.example               # Reference env — copy to .env
config.yaml                # Active config (gitignored)
.env                       # Active secrets (gitignored)
request_transformer.py     # Request/response transformation callback
Dockerfile                 # Docker deployment (litellm v1.83.7)
docker-compose.yml         # Docker orchestration (litellm + postgres)
install.sh                 # Bare-metal installer (pip + systemd)
README.md                  # Setup, user onboarding, container networking
```

## Deployment

### Docker (default)

```bash
docker compose up -d --build
```

Rebuilds the image and restarts. Brings up a `postgres` service (named volume
`litellm-postgres-data`, healthcheck-gated `depends_on`) and injects
`DATABASE_URL` into the litellm service. Postgres is not published to the host.
Config files are bind-mounted read-only.

Admin UI: `http://<host>:4000/ui` — username `admin`, password `LITELLM_MASTER_KEY`.

### Bare Metal (low-disk servers)

```bash
sudo ./install.sh              # Install (first run) or restart (subsequent runs)
sudo ./install.sh --uninstall  # Remove everything
```

Installs litellm via pip in a venv at `/opt/litellm-proxy/`, runs as a systemd service on port 4000. Files are symlinked from the repo — no copying.

There is no compose file on this path, so **Postgres must be supplied separately**
(local `apt install postgresql`, or a managed instance) and its connection string
put in `.env` as `DATABASE_URL`. When `install.sh` sees `DATABASE_URL` it installs
the `extra_proxy` extra (which carries `prisma`) and runs `prisma generate`;
without it the proxy still starts, but the Admin UI and virtual keys are
unavailable. See README.md → "Bare metal: providing PostgreSQL".

## Update Workflow

After making changes to `request_transformer.py` or `config.yaml`:

- **Docker:** `docker compose up -d` (bind-mounted files, restart picks up changes)
- **Bare metal:** `git pull && sudo ./install.sh` (files are symlinked, script detects existing install and just restarts)

## Version Pinning

LiteLLM version is pinned in both deployment methods:
- `Dockerfile`: image tag `main-v1.83.7-stable`
- `install.sh`: pip install `litellm[proxy]==1.83.7`

Keep these in sync when upgrading.

## Key Design Decisions

- PostgreSQL-backed — required by the Admin UI (Prisma). `allow_requests_on_db_unavailable: true`
  keeps inference serving if the DB goes down; only UI/key-management degrade.
- LiteLLM native auth: `master_key` for admin, per-teammate virtual keys (`sk-...`)
  minted via the UI or `/key/generate`. No `custom_auth` handler, no shared static token —
  `general_settings.custom_auth` **replaces** LiteLLM's entire auth chain
  (`user_api_key_auth.py`), so master key, virtual keys and the UI session JWT are
  never checked while it is set. There is no "both auths" mode in OSS.
- `master_key` and `disable_spend_logs` live in `general_settings`, not `litellm_settings` —
  that is where `proxy_server.py` actually reads them from.
- `store_model_in_db: false` — models are declared in `config.yaml`, which stays the
  single source of truth (mirrored by `config.yaml.example`).
- Virtual keys are enforced on passthrough routes (`/anthropic/*`) too, because
  `user_api_key_auth` is a FastAPI `Depends` on those handlers.
- Token rotation pool via `CLAUDE_OAUTH_TOKENS` with automatic cooldown on 429s
- Tool schema flattening for Anthropic API compatibility (oneOf/allOf/anyOf)
