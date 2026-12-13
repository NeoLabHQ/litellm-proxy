# LiteLLM Proxy

LiteLLM proxy for Claude Code — routes Anthropic API calls to alternative providers with token rotation and request transformation.

## Project Structure

```
.env.example               # Reference env — copy to .env
.env                       # Active secrets for local dev (gitignored)
config.yaml                # LiteLLM config (committed, baked into the image)
request_transformer.py     # Request/response transformation callback
Dockerfile                 # The deployment image (litellm v1.83.7)
fly.toml                   # Fly.io deployment config
docker-compose.yml         # Local development only (LiteLLM + Postgres)
```

## Deployment

### Fly.io (production)

```bash
fly deploy
```

Builds the image from `Dockerfile` and deploys a single always-on machine. Postgres is a Fly Managed Postgres cluster attached with `fly mpg attach` (direct URL, not PgBouncer). Secrets go through `fly secrets set`. See README "Deploy to Fly.io" for first-time setup.

### Docker Compose (local development)

```bash
docker compose up -d --build
```

Starts LiteLLM and a bundled Postgres. `config.yaml` and `request_transformer.py` are bind-mounted read-only.

## Update Workflow

After making changes to `request_transformer.py` or `config.yaml`:

- **Local:** `docker compose restart litellm` (bind-mounted files, restart picks up changes)
- **Fly.io:** `fly deploy` (files are baked into the image)

Models, fallbacks and user keys are managed in the Admin UI (`/ui`) — no redeploy needed.

## Version Pinning

LiteLLM version is pinned in `Dockerfile`: image tag `main-v1.83.7-stable`.

## Key Design Decisions

- Postgres-backed virtual keys — master key is admin (UI login, issues keys), per-user `sk-...` keys authenticate requests; spend tracked per key, prompts/responses not stored
- Fail closed — no `allow_requests_on_db_unavailable`; requests are rejected when the DB is unreachable
- `config.yaml` holds only the `anthropic/*` wildcard; other providers and fallbacks are added in the UI (`store_model_in_db: true`)
- `LITELLM_SALT_KEY` encrypts UI-stored provider credentials — never change it once set
- Fly.io deploy: single always-on machine (no auto-stop cutting streams, no concurrent startup migrations)
- Token rotation pool via `CLAUDE_OAUTH_TOKENS` with automatic cooldown on 429s
- Tool schema flattening for Anthropic API compatibility (oneOf/allOf/anyOf)
