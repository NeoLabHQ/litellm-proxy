# LiteLLM Proxy for Claude Code

## Problem

Claude Code only speaks the Anthropic API. If you want to use alternative LLM providers (GLM, Kimi, OpenRouter, etc.) or rotate multiple Claude OAuth tokens across a team, there is no built-in way to do it.

## Solution

A [LiteLLM](https://github.com/BerriAI/litellm) proxy with a custom request transformer that converts Anthropic API calls into requests compatible with various providers. Claude Code connects to the proxy as if it were talking to Anthropic, and the proxy handles the rest.

Access control is LiteLLM's own, database-backed auth: you log into the Admin UI with the master key and mint one **virtual key** per teammate. There is no shared static token any more — see [Migrating from `PROXY_STATIC_TOKEN`](#migrating-from-proxy_static_token).

---

## Quick Start (Docker Compose)

1. Create your config and secrets:

   ```bash
   cp .env.example .env
   cp config.yaml.example config.yaml
   ```

2. Fill in `.env`. The two that matter for access control:

   ```env
   # Root admin credential — Admin UI password and /key/* bearer token.
   LITELLM_MASTER_KEY=sk-...            # echo "sk-$(openssl rand -hex 32)"

   # Bundled Postgres. Change the password before exposing the proxy.
   POSTGRES_USER=litellm
   POSTGRES_PASSWORD=...                # openssl rand -hex 16
   POSTGRES_DB=litellm
   ```

   Plus whichever provider keys you use (`ZAI_API_KEY`, `KIMI_API_KEY`, `OPENROUTER_API_KEY`, `CLAUDE_OAUTH_TOKENS`).

3. Customize `config.yaml` (add/remove models, adjust fallbacks).

4. Start it:

   ```bash
   docker compose up -d --build
   ```

   Compose starts two services:

   | Service | Image | Notes |
   |---------|-------|-------|
   | `litellm` | built from `Dockerfile` (`main-v1.83.7-stable`) | published on host port `4000` |
   | `postgres` | `postgres:16.15-alpine` | **not** published to the host |

   `litellm` waits on a `pg_isready` healthcheck (`depends_on: condition: service_healthy`) before starting, and receives `DATABASE_URL` derived from the `POSTGRES_*` variables. LiteLLM applies its Prisma migrations itself on startup, so there is no separate migration step.

   Data lives in the named volume `litellm-postgres-data` and survives `docker compose down`. `docker compose down -v` **deletes every virtual key.**

5. Verify and log in:

   ```bash
   curl -fsS http://localhost:4000/health/liveliness
   ```

   Then open `http://localhost:4000/ui` — username `admin`, password = your `LITELLM_MASTER_KEY`.

### Why Postgres is not published to the host

The `postgres` service has no `ports:` entry on purpose. Only `litellm` talks to it, and it does so over the compose network by service name (`postgres:5432`). Publishing `5432` would expose the database — default credentials included — to the host and, on most Docker installs, straight through the host firewall, because Docker writes its own iptables rules. For ad-hoc access use the container instead:

```bash
docker compose exec postgres psql -U litellm -d litellm
```

### Pointing at an external / managed Postgres

Set `DATABASE_URL` in `.env`. It takes precedence over the `POSTGRES_*` variables:

```env
DATABASE_URL=postgresql://user:password@db.example.com:5432/litellm
```

The bundled `postgres` service still starts; remove it from `docker-compose.yml` (along with the `depends_on` block and the volume) if you do not want it.

---

## Bare Metal (low-disk servers)

```bash
sudo ./install.sh              # Install (first run) or restart (subsequent runs)
sudo ./install.sh --uninstall  # Remove everything
```

Installs `litellm[proxy]==1.83.7` into a venv at `/opt/litellm-proxy/`, symlinks `config.yaml`, `request_transformer.py` and `.env` from the repo, and runs it as the `litellm-proxy` systemd unit on port 4000.

- Update after code changes: `git pull && sudo ./install.sh`
- Logs: `journalctl -u litellm-proxy -f`
- Remove: `sudo ./install.sh --uninstall`

### Bare metal: providing PostgreSQL

There is no compose file on this path, so **`install.sh` does not run a database for you.** You supply one and put its connection string in `.env` as `DATABASE_URL`. Pick either option below, then re-run `sudo ./install.sh`.

When `install.sh` sees a `DATABASE_URL` line in `.env` it does two extra things that a plain `litellm[proxy]` install skips:

1. installs `litellm[proxy,extra_proxy]` — the `prisma` Python package lives in the `extra_proxy` extra, **not** in `proxy`;
2. runs `prisma generate --schema=<venv>/.../litellm/proxy/schema.prisma`, which downloads the Prisma engine binaries.

Budget a few hundred MB of disk for those two steps — the reason they are gated behind `DATABASE_URL` rather than done unconditionally, given this path exists for low-disk servers. Schema migrations themselves are applied by LiteLLM on startup.

Without `DATABASE_URL` the proxy still starts and still serves inference, but the Admin UI, virtual keys and spend tracking are unavailable and `install.sh` prints a warning. In that state the proxy accepts only the master key — usable for a single-operator setup, not for onboarding a team.

**Option A — local PostgreSQL on the same host** (simplest; keeps the DB on loopback):

```bash
sudo apt-get update && sudo apt-get install -y postgresql
DB_PASS="$(openssl rand -hex 16)"
sudo -u postgres psql <<SQL
CREATE ROLE litellm LOGIN PASSWORD '${DB_PASS}';
CREATE DATABASE litellm OWNER litellm;
SQL
echo "DATABASE_URL=postgresql://litellm:${DB_PASS}@localhost:5432/litellm"
```

Append that last line to `.env`, then `sudo ./install.sh`. The systemd unit is ordered `After=network.target postgresql.service`, so a local Postgres comes up first; the `After=` is pure ordering and is a harmless no-op when Postgres is remote or absent.

**Option B — managed / remote PostgreSQL** (RDS, Cloud SQL, Neon, Supabase, …): create a database and paste its connection string into `.env`:

```env
DATABASE_URL=postgresql://user:password@db.example.com:5432/litellm?sslmode=require
```

The `.env` file is read by systemd via `EnvironmentFile=`, so `DATABASE_URL` reaches the proxy process either way.

> **Surviving a DB outage.** `general_settings.allow_requests_on_db_unavailable: true` is set in `config.yaml`, so if Postgres goes down the proxy keeps serving inference on cached key state. Only the Admin UI and key management degrade.

---

## Onboarding a New User

The shared token is gone: every teammate gets their own **virtual key**, which you can budget, rate-limit, attribute spend to, and revoke individually.

### 1. Log into the Admin UI

Open `http://<your-server>:4000/ui`.

| Field | Value |
|-------|-------|
| Username | `admin` (override with `UI_USERNAME`) |
| Password | your `LITELLM_MASTER_KEY` (override with `UI_PASSWORD`) |

Never give `LITELLM_MASTER_KEY` to a teammate — it is the root credential and can mint and delete keys.

### 2. Create a virtual key

**In the UI:** *Virtual Keys* → *+ Create New Key*. Set:

- **Key Alias** — the teammate's name, so spend is attributable (`alice`)
- **Models** — which `model_name` entries from `config.yaml` they may call. `anthropic/*` covers the Claude wildcard route; leave empty for all models
- **Max Budget / Duration** — optional guard rails
- **RPM / TPM limits** — optional

Copy the `sk-...` value shown once on creation. It is stored hashed and cannot be shown again — regenerate it if lost.

**Same thing over the API:**

```bash
curl -sS http://<your-server>:4000/key/generate \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" \
  -H "Content-Type: application/json" \
  -d '{
        "key_alias": "alice",
        "models": ["anthropic/*", "glm"],
        "max_budget": 50,
        "budget_duration": "30d",
        "duration": "90d"
      }'
```

Response contains the key:

```json
{ "key": "sk-...", "key_alias": "alice", "expires": "...", "models": ["anthropic/*", "glm"] }
```

- `duration` — when the key itself expires (omit for no expiry)
- `budget_duration` — how often `max_budget` resets

### 3. Hand the teammate three things

1. the proxy URL, e.g. `http://your-server:4000`
2. their `sk-...` virtual key
3. the model alias to use (`anthropic/claude-sonnet-4-6`, `glm`, `kimi`, … — whatever your `config.yaml` defines)

### 4. They configure Claude Code

In `~/.claude/settings.json` (or a per-project `.claude/settings.json`):

```json
{
  "env": {
    "ANTHROPIC_BASE_URL": "http://your-server:4000",
    "ANTHROPIC_AUTH_TOKEN": "sk-their-virtual-key",
    "ANTHROPIC_MODEL": "glm",
    "API_TIMEOUT_MS": "3000000",
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"
  }
}
```

- `ANTHROPIC_BASE_URL` — the proxy. See [Accessing the proxy from a container](#accessing-the-proxy-from-a-container-or-devcontainer) if Claude Code runs inside one.
- `ANTHROPIC_AUTH_TOKEN` — sent as `Authorization: Bearer <key>`, which is exactly where LiteLLM looks for the virtual key. No `ANTHROPIC_CUSTOM_HEADERS` needed any more.
- `ANTHROPIC_MODEL` — a `model_name` from `config.yaml`

Quick check from their machine:

```bash
curl -sS http://your-server:4000/v1/models -H "Authorization: Bearer sk-their-virtual-key"
```

A `401` means the key is wrong, revoked or expired.

To skip the Claude Code onboarding screen, add to `~/.claude.json`:

```json
{ "hasCompletedOnboarding": true }
```

### 5. Revoking access

When someone leaves, or a key leaks:

**UI:** *Virtual Keys* → row menu → *Delete*.

**API — delete permanently** (by key, or by alias if you did not keep the value):

```bash
curl -sS http://<your-server>:4000/key/delete \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" \
  -H "Content-Type: application/json" \
  -d '{"keys": ["sk-their-virtual-key"]}'

curl -sS http://<your-server>:4000/key/delete \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" \
  -H "Content-Type: application/json" \
  -d '{"key_aliases": ["alice"]}'
```

**API — block temporarily** (reversible with `/key/unblock`, keeps the spend history):

```bash
curl -sS http://<your-server>:4000/key/block \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" \
  -H "Content-Type: application/json" \
  -d '{"key": "sk-their-virtual-key"}'
```

List what exists with `GET /key/list` (same `Authorization` header).

> Revocation is not instantaneous on a busy proxy: LiteLLM caches key lookups in memory for a short TTL. If it must take effect immediately, restart the proxy after deleting.

> **Caveat — `CLAUDE_TOKEN_MODE=passthrough`.** In passthrough mode `request_transformer.py` forwards the client's own `Authorization` token upstream to Anthropic. With virtual keys that token is now an `sk-...` proxy key, not a Claude OAuth token, so Anthropic will reject it. Keep the default `rotate` mode when clients authenticate with virtual keys.

---

## Accessing the Proxy from a Container or Devcontainer

**The trap:** inside a container, `localhost` and `0.0.0.0` mean *that container*, not your machine. Setting `ANTHROPIC_BASE_URL=http://localhost:4000` in a devcontainer makes Claude Code dial port 4000 of the devcontainer itself, which nothing is listening on — connection refused, even though the proxy is running fine on the host.

(The proxy does bind `0.0.0.0:4000` — LiteLLM's default, and `install.sh` passes only `--port 4000`. Binding is not the problem; name resolution is.)

Pick the URL that matches where Claude Code is running:

| Claude Code runs… | `ANTHROPIC_BASE_URL` | Requires |
|---|---|---|
| On the host, proxy on the same host | `http://localhost:4000` | — |
| On another machine on the network | `http://<server-ip-or-dns>:4000` | port 4000 reachable |
| In a container, **Docker Desktop** (macOS / Windows) | `http://host.docker.internal:4000` | nothing — Docker Desktop provides the name |
| In a container, **plain Docker on Linux** | `http://host.docker.internal:4000` | you must add the host mapping (below) |
| In a container, plain Linux, no mapping added | `http://172.17.0.1:4000` | the `docker0` bridge gateway IP — check yours with `ip route \| awk '/default/ {print $3}'` from inside the container |
| In a container on the **same compose project** as the proxy | `http://litellm:4000` | shared compose network; use the service name |

### The `host.docker.internal` mapping on Linux

Docker Desktop resolves `host.docker.internal` automatically. Plain Docker on Linux does not — you have to inject it:

`docker-compose.yml` of the *consuming* project:

```yaml
services:
  app:
    extra_hosts:
      - "host.docker.internal:host-gateway"
```

`docker run`:

```bash
docker run --add-host=host.docker.internal:host-gateway ...
```

`host-gateway` is a Docker-provided alias that resolves to the host's gateway address, so the same file works on Desktop and on Linux.

### This repo's own devcontainer

`.devcontainer/devcontainer.json` already has a `containerEnv` block. Add `ANTHROPIC_BASE_URL` to it, and add a `runArgs` entry so the hostname resolves on Linux hosts too:

```jsonc
{
  "name": "Agent Sandbox",
  "image": "neolabhq/sandbox:latest",
  "remoteUser": "vscode",
  "runArgs": ["--add-host=host.docker.internal:host-gateway"],
  "containerEnv": {
    "CLAUDE_CODE_OAUTH_TOKEN": "${localEnv:CLAUDE_CODE_OAUTH_TOKEN}",
    "ANTHROPIC_API_KEY": "${localEnv:ANTHROPIC_API_KEY}",
    "CONTEXT7_API_KEY": "${localEnv:CONTEXT7_API_KEY}",
    "NODE_ENV": "development",

    "ANTHROPIC_BASE_URL": "http://host.docker.internal:4000",
    "ANTHROPIC_AUTH_TOKEN": "${localEnv:LITELLM_VIRTUAL_KEY}"
  }
}
```

`${localEnv:...}` reads from the environment of whoever launches the container, so the virtual key stays out of git. Export it on your host first:

```bash
export LITELLM_VIRTUAL_KEY=sk-...
```

Rebuild the container after editing (`Dev Containers: Rebuild Container`, or `just stop-sandbox && just sandbox`) — `containerEnv` is applied at container creation.

Verify from inside:

```bash
curl -fsS http://host.docker.internal:4000/health/liveliness
curl -sS  http://host.docker.internal:4000/v1/models -H "Authorization: Bearer $ANTHROPIC_AUTH_TOKEN"
```

### Other projects' devcontainers

Identical, minus the repo-specific keys:

```jsonc
{
  "runArgs": ["--add-host=host.docker.internal:host-gateway"],
  "containerEnv": {
    "ANTHROPIC_BASE_URL": "http://host.docker.internal:4000",
    "ANTHROPIC_AUTH_TOKEN": "${localEnv:LITELLM_VIRTUAL_KEY}",
    "ANTHROPIC_MODEL": "glm"
  }
}
```

If that project's devcontainer is defined by a `docker-compose.yaml` instead of an image, put the mapping in the compose service as `extra_hosts` rather than `runArgs`.

---

## Migrating from `PROXY_STATIC_TOKEN`

`custom_auth.py` and the shared `PROXY_STATIC_TOKEN` are **removed**. The reason is not cosmetic: `general_settings.custom_auth` *replaces* LiteLLM's entire auth chain rather than adding to it, so while it was configured the master key, virtual keys and the UI session cookie were never checked — which is why the Admin UI could not be used at all. LiteLLM OSS has no "both auths" mode.

What to do:

1. **Operators** — pull, then:
   - remove the `PROXY_STATIC_TOKEN=` line from your `.env` (it is now inert; it is gitignored, so nothing did it for you);
   - make sure `LITELLM_MASTER_KEY` is set and strong (`echo "sk-$(openssl rand -hex 32)"`);
   - add the database settings: `POSTGRES_USER` / `POSTGRES_PASSWORD` / `POSTGRES_DB` for Docker Compose, or `DATABASE_URL` for bare metal (see `.env.example`);
   - redeploy — `docker compose up -d --build`, or `sudo ./install.sh`;
   - mint one virtual key per teammate (see [Onboarding a New User](#onboarding-a-new-user)).
2. **Teammates** — replace this in their Claude Code settings:

   ```diff
   - "ANTHROPIC_CUSTOM_HEADERS": "x-litellm-api-key: YOUR_PROXY_STATIC_TOKEN",
   + "ANTHROPIC_AUTH_TOKEN": "sk-their-virtual-key",
   ```

   If they also used `x-claude-token-mode` in `ANTHROPIC_CUSTOM_HEADERS`, keep only that header and drop the `x-litellm-api-key` part.

Everyone's requests will 401 until they have a virtual key, so mint the keys before you redeploy.

---

## How It Works

### Request Transformer

The proxy includes `request_transformer.py` — a custom LiteLLM callback that solves several compatibility problems when routing Anthropic API traffic to different providers:

1. **Claude OAuth Token Rotation** — Maintains a pool of Claude OAuth tokens (`CLAUDE_OAUTH_TOKENS` env var) and round-robins across them. Tokens that hit rate limits are automatically placed on a 60-second cooldown. When all tokens are cooling down, the one expiring soonest is used.

2. **OAuth Header Stripping** — Claude Code sends OAuth `Authorization` headers with every request. Non-Anthropic providers (GLM, Kimi) reject these headers. The transformer recursively strips them before forwarding.

3. **Thinking Block Removal (Requests)** — Some providers return "thinking" blocks in responses. Claude Code caches these in conversation history. When the conversation later routes to Anthropic, these cached blocks cause validation errors because Anthropic requires non-empty thinking content. The transformer strips thinking blocks from outgoing messages.

4. **Thinking Block Removal (Responses)** — OpenRouter returns reasoning/thinking blocks that would pollute the conversation cache. The transformer strips them from responses at the source.

5. **Tool Schema Flattening** — Anthropic rejects `oneOf`/`allOf`/`anyOf` at the top level of a tool's `input_schema`; the transformer merges sub-schemas into a flat object schema first.

The transformer handles transformation and token rotation only. It performs no authentication — that is LiteLLM's job now.

### Authentication

LiteLLM's native, database-backed auth:

| Credential | Who holds it | What it can do |
|---|---|---|
| `LITELLM_MASTER_KEY` | operator only | Admin UI login, all `/key/*` management, every model |
| Virtual key (`sk-...`) | one per teammate | inference on its allowed models, within its budget/limits |

Both are presented the same way — `Authorization: Bearer <value>` — which is what `ANTHROPIC_AUTH_TOKEN` sets in Claude Code.

Virtual keys are enforced on the Anthropic passthrough routes (`/anthropic/*`) as well as the standard ones, because `user_api_key_auth` is a FastAPI `Depends` on those handlers.

### Claude OAuth Token Rotation

If your team uses multiple Claude Code Link sessions, you can pool the OAuth tokens for load balancing:

1. Each team member completes the Claude Code OAuth flow (Claude Code Link) to obtain an `sk-ant-oat-...` token
2. Collect the tokens and set them as a comma-separated list in the `CLAUDE_OAUTH_TOKENS` env var
3. The proxy rotates through tokens automatically, cooling down rate-limited ones

This is independent of virtual keys: a teammate authenticates to the *proxy* with their virtual key, and the proxy authenticates to *Anthropic* with a pooled OAuth token.

### Token Mode Control

By default the proxy rotates tokens from the `CLAUDE_OAUTH_TOKENS` pool for all Claude requests. **Passthrough** mode instead forwards each client's own `Authorization` token to the Anthropic API as-is.

**Global setting** (env var):

```env
CLAUDE_TOKEN_MODE=passthrough   # or "rotate" (default)
```

**Per-request override** (header) — note that this is now the *only* thing `ANTHROPIC_CUSTOM_HEADERS` is used for:

```json
{
  "env": {
    "ANTHROPIC_CUSTOM_HEADERS": "x-claude-token-mode: passthrough"
  }
}
```

| Mode | Behavior |
|------|----------|
| `rotate` | Server picks next token from `CLAUDE_OAUTH_TOKENS` pool (default) |
| `passthrough` | Client's own Authorization token is forwarded to Claude API |

If mode is `rotate` but no tokens are configured in `CLAUDE_OAUTH_TOKENS`, the proxy automatically falls back to passthrough.

Passthrough conflicts with virtual-key auth — see the caveat under [Revoking access](#5-revoking-access).

### Provider Switching

The proxy routes requests to different providers based on the model name. Supported models are configured in `config.yaml`:

| Model | Provider | Description |
|-------|----------|-------------|
| `glm` | ZAI API | GLM-5 |
| `glm-fast` | ZAI API | GLM-5-AIR (faster) |
| `kimi` | Kimi API | Kimi-for-coding |
| `openrouter` | OpenRouter | Qwen 3.6 Plus (free) |
| `anthropic/*` | Anthropic | All Claude models via OAuth wildcard |

Fallbacks: `anthropic/*` -> `glm`, `anthropic/claude-haiku-*` -> `glm-fast`

---

## Configuration

- **`config.yaml`** — Model routing, fallbacks, and LiteLLM settings. Customized per deployment; see `config.yaml.example` for the reference configuration. Both files must be kept in sync.
- **`.env`** — API keys, master key and database settings. See `.env.example`.
- **`request_transformer.py`** — Request/response transformation callback.

Settings worth knowing about in `config.yaml`:

| Key | Value | Why |
|---|---|---|
| `general_settings.master_key` | `os.environ/LITELLM_MASTER_KEY` | LiteLLM reads the master key from `general_settings` (or the env var) — **not** from `litellm_settings`, where it is silently ignored |
| `general_settings.allow_requests_on_db_unavailable` | `true` | keep serving inference through a Postgres outage |
| `general_settings.disable_spend_logs` | `false` | write spend logs so the UI's Usage and Logs pages populate. Also read from `general_settings`, not `litellm_settings` |
| `general_settings.store_model_in_db` | `false` | models stay declared in `config.yaml`, so it remains the single source of truth. Flip to `true` only if you would rather manage models from the Admin UI |
| `litellm_settings.turn_off_message_logging` | `true` | prompt and response bodies are never persisted, only metadata and spend |

## Version Pinning

LiteLLM is pinned in two places that must stay in sync:

- `Dockerfile` — image tag `main-v1.83.7-stable`
- `install.sh` — `litellm[proxy]==1.83.7`

Postgres is pinned to `postgres:16.15-alpine` in `docker-compose.yml`. Bumping the major version requires a dump/restore of the `litellm-postgres-data` volume.
