---
title: Switch proxy to Postgres-backed virtual keys and prepare Fly.io deployment
---

## Initial User Prompt

in this branch we will change this design decision, now it will work with postgres, need update docker-compose and prepare it for deployment, update custom auth, plus it should also work with user specific tokens issued in UI

### Requirements

Decisions made during brainstorming:

- Remove the shared static token (`PROXY_STATIC_TOKEN`) entirely.
- Delete `custom_auth.py`; rely on LiteLLM built-in virtual key auth (master key = admin, per-user keys issued in the Admin UI).
- Remove the bare-metal install (`install.sh`). The only deployment artifact is the image built from `Dockerfile`.
- Deployment target is Fly.io. `docker-compose.yml` is for local development only.
- Postgres: bundled in docker-compose for development; in production a Fly Managed Postgres cluster is attached (`fly mpg create` + `fly mpg attach`). Fly cannot declare databases in `fly.toml`, so this goes in README instructions.
- Models: `config.yaml` keeps only the `anthropic/*` OAuth wildcard + settings; other providers (glm, kimi, openrouter) and fallbacks are added via the UI (`store_model_in_db: true`).
- Tracking: enable spend logs (`disable_spend_logs: false`), keep `turn_off_message_logging: true` (no prompt/response storage). No budgets/rate limits.
- Claude token selection: unchanged (`CLAUDE_TOKEN_MODE` rotate pool). Passthrough mode is out of scope — do not document or test it. `request_transformer.py` is not changed.
- Config packaging: approach 1 — `config.yaml` is committed (it already is tracked; its `.gitignore` line is ineffective) and baked into the image.

#### Architecture and components

- `Dockerfile`: `COPY config.yaml` and `request_transformer.py` into the image (today the transformer is only bind-mounted by compose, so the image lacks it). Remove `--detailed_debug` from `CMD`.
- `fly.toml` (new): build from `Dockerfile`; `[http_service]` `internal_port = 4000`, `force_https = true`, `auto_stop_machines = "off"`, `min_machines_running = 1` (avoid cutting streams); health check on `/health/liveliness` with ~60s grace period (Prisma migrations on startup); `[[vm]] memory = "1gb"`; `[env]` `CLAUDE_TOKEN_MODE`. All other values via `fly secrets set`. Single machine (avoid concurrent startup migrations).
- `docker-compose.yml`: `litellm` service built from `Dockerfile` + `postgres:16-alpine` with healthcheck, named volume, `depends_on: service_healthy`; `DATABASE_URL` points at the compose Postgres; `config.yaml` and `request_transformer.py` bind-mounted; `custom_auth.py` mount removed.
- `config.yaml`: keep `anthropic/*` wildcard, callbacks, and the rate-limit settings from commit a8378b2 (`disable_cooldowns`, `enable_pre_call_checks`, `max_parallel_requests: null`, `global_max_parallel_requests: null`); add `store_model_in_db: true`; set `disable_spend_logs: false`; remove `custom_auth` and `allow_requests_on_db_unavailable`; keep the commented provider blocks only as examples of what to add via the UI.
- Delete: `custom_auth.py`, `install.sh`, `config.yaml.example`, `config.yaml` line in `.gitignore`.
- `.env.example`: remove `PROXY_STATIC_TOKEN` and provider API keys; add `DATABASE_URL`, `LITELLM_SALT_KEY`, optional `UI_USERNAME`/`UI_PASSWORD`; keep `LITELLM_MASTER_KEY`, `CLAUDE_OAUTH_TOKENS`, `CLAUDE_TOKEN_MODE`.

#### Auth and data flow

- LiteLLM built-in auth only. Master key → admin (UI login at `/ui`, issuing user keys). Per-user `sk-...` keys → validated against Postgres, spend tracked per key.
- Claude Code client: `ANTHROPIC_BASE_URL=<proxy>`, `ANTHROPIC_AUTH_TOKEN=sk-<user key>` (sent as `Authorization`). `request_transformer` already strips `Authorization` and injects a pooled OAuth token before calling Anthropic.

#### Fly.io deployment

- Use the **direct** Managed Postgres URL (default from `fly mpg attach` on the Developer plan), not the PgBouncer pooled one — Prisma uses prepared statements that break under transaction pooling.

#### Error handling

- Remove `allow_requests_on_db_unavailable`: with virtual keys it could let unvalidated requests through when the DB is unreachable (verify exact 1.83.7 behavior during planning). Fail closed.
- `LITELLM_SALT_KEY` must be set once and never changed, otherwise UI-stored provider credentials cannot be decrypted — document this.
- Claude 429 handling stays in `request_transformer` cooldown pool (unchanged).

#### Documentation

- README: remove bare-metal and static-token sections. Add a short "Deploy to Fly.io" section:
  1. `fly launch --no-deploy` (reuse existing `fly.toml`)
  2. `fly mpg create --name litellm-db --region <region>` then `fly mpg attach <cluster-id> -a <app>`
  3. `fly secrets set LITELLM_MASTER_KEY=... LITELLM_SALT_KEY=... CLAUDE_OAUTH_TOKENS=...`
  4. `fly deploy`
  5. Open `https://<app>.fly.dev/ui`, log in with master key, add providers, issue user keys
  6. Claude Code client setup (`ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN`)
- README: short local dev section (`cp .env.example .env && docker compose up -d --build`).
- `CLAUDE.md`: update project structure, deployment, update workflow, version pinning (Dockerfile only), and key design decisions (Postgres-backed virtual keys, UI-managed models, Fly.io deploy) — replacing "No database" and "Static token auth".

#### Testing (docker compose only; Fly.io verification done manually by user later)

1. `docker compose up -d --build` starts cleanly; Postgres healthy; LiteLLM runs migrations without errors.
2. `/ui` login with master key works.
3. Issue a user key in UI; request with it to `/v1/messages` returns 200 and appears in spend logs.
4. Request with no key and with an invalid key returns 401.
5. Add a model (e.g. glm) via UI; it is routable without restart.
6. Stop the Postgres container; requests are rejected (not allowed through unauthenticated).

## Description

// Will be filled in future stages by business analyst
