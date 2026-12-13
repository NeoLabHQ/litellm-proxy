# LiteLLM Proxy for Claude Code

## Problem

Claude Code only speaks the Anthropic API. If you want to use alternative LLM providers (GLM, Kimi, OpenRouter, etc.) or rotate multiple Claude OAuth tokens across a team, there is no built-in way to do it.

## Solution

A [LiteLLM](https://github.com/BerriAI/litellm) proxy with a custom request transformer that converts Anthropic API calls into requests compatible with various providers. Claude Code connects to the proxy as if it were talking to Anthropic, and the proxy handles the rest.

## Quick Start

### Local Development

1. Configure environment:
   ```bash
   cp .env.example .env
   ```
   Edit `.env` and set `LITELLM_MASTER_KEY`, `LITELLM_SALT_KEY` and `CLAUDE_OAUTH_TOKENS`.
   Generate keys: `echo "sk-$(openssl rand -hex 32)"`

2. Start the proxy with a bundled Postgres:
   ```bash
   docker compose up -d --build
   ```

3. Open http://localhost:4000/ui, log in with the master key, add providers and issue user keys.

### Deploy to Fly.io

1. Create the app from the existing `fly.toml` (set `app` and `primary_region` first):
   ```bash
   fly launch --no-deploy
   ```
2. Create a Managed Postgres cluster and attach it (sets the `DATABASE_URL` secret):
   ```bash
   fly mpg create --name litellm-db --region <region>
   fly mpg attach <cluster-id> -a <app>
   ```
   Use the **direct** connection URL (the default on the Developer plan), not the PgBouncer pooled one — Prisma's prepared statements break under transaction pooling.
3. Set secrets:
   ```bash
   fly secrets set LITELLM_MASTER_KEY=sk-... LITELLM_SALT_KEY=sk-... CLAUDE_OAUTH_TOKENS=sk-ant-oat-...,sk-ant-oat-...
   ```
   `LITELLM_SALT_KEY` encrypts provider credentials stored in the database — set it once and never change it.
4. Deploy:
   ```bash
   fly deploy
   ```
5. Open `https://<app>.fly.dev/ui`, log in with the master key, add providers (Models) and issue user keys (Virtual Keys).

## Claude Code Client Setup

Add to your Claude Code settings (`~/.claude/settings.json` or per-project `.claude/settings.json`):

```json
{
  "env": {
    "ANTHROPIC_BASE_URL": "https://<app>.fly.dev",
    "ANTHROPIC_AUTH_TOKEN": "sk-<your user key>",
    "ANTHROPIC_MODEL": "glm",
    "API_TIMEOUT_MS": "3000000",
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"
  }
}
```

- `ANTHROPIC_BASE_URL` — point to your proxy instance (`http://localhost:4000` for local development)
- `ANTHROPIC_AUTH_TOKEN` — your personal virtual key issued in the Admin UI (sent as `Authorization: Bearer ...`)
- `ANTHROPIC_MODEL` — optional; a model name added in the Admin UI (e.g., `glm`, `kimi`, `openrouter`). Omit to use Claude models.
- `API_TIMEOUT_MS` — request timeout in milliseconds (useful for slow models)
- `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` — disables telemetry and non-essential network requests

To skip the Claude Code onboarding screen, add to `~/.claude.json`:

```json
{
  "hasCompletedOnboarding": true
}
```

## How It Works

### Request Transformer

The proxy includes `request_transformer.py` — a custom LiteLLM callback that solves several compatibility problems when routing Anthropic API traffic to different providers:

1. **Claude OAuth Token Rotation** — Maintains a pool of Claude OAuth tokens (`CLAUDE_OAUTH_TOKENS` env var) and round-robins across them. Tokens that hit rate limits are automatically placed on a 60-second cooldown. When all tokens are cooling down, the one expiring soonest is used.

2. **OAuth Header Stripping** — Claude Code sends OAuth `Authorization` headers with every request. Non-Anthropic providers (GLM, Kimi) reject these headers. The transformer recursively strips them before forwarding.

3. **Thinking Block Removal (Requests)** — Some providers return "thinking" blocks in responses. Claude Code caches these in conversation history. When the conversation later routes to Anthropic, these cached blocks cause validation errors because Anthropic requires non-empty thinking content. The transformer strips thinking blocks from outgoing messages.

4. **Thinking Block Removal (Responses)** — OpenRouter returns reasoning/thinking blocks that would pollute the conversation cache. The transformer strips them from responses at the source.

### Authentication

The proxy uses LiteLLM's built-in virtual keys, stored in Postgres. The master key (`LITELLM_MASTER_KEY`) is the admin credential: it logs into the Admin UI at `/ui` and issues per-user `sk-...` keys. Every request must carry a valid key; spend is tracked per key (prompts and responses are not stored). If the database is unreachable, requests are rejected rather than let through unauthenticated.

### Claude OAuth Token Rotation

If your team uses multiple Claude Code Link sessions, you can pool the OAuth tokens for load balancing:

1. Each team member completes the Claude Code OAuth flow (Claude Code Link) to obtain an `sk-ant-oat-...` token
2. Collect the tokens and set them as a comma-separated list in the `CLAUDE_OAUTH_TOKENS` env var
3. The proxy rotates through tokens automatically, cooling down rate-limited ones

This allows the team to share Claude API capacity across multiple live sessions.

### Provider Switching

The proxy routes requests to different providers based on the model name. `config.yaml` only defines the Claude wildcard; other providers and fallbacks are added in the Admin UI and stored in Postgres (`store_model_in_db`), so they are routable without a restart. The commented blocks in `config.yaml` show reference values:

| Model | Provider | Description |
|-------|----------|-------------|
| `anthropic/*` | Anthropic | All Claude models via OAuth wildcard (`config.yaml`) |
| `glm` | ZAI API | GLM-5 (add via UI) |
| `glm-fast` | ZAI API | GLM-5-AIR, faster (add via UI) |
| `kimi` | Kimi API | Kimi-for-coding (add via UI) |
| `openrouter` | OpenRouter | Qwen 3.6 Plus, free (add via UI) |

## Configuration

- **`config.yaml`** — Claude wildcard model and LiteLLM settings. Committed and baked into the image.
- **`.env`** — Secrets and database URL for local development. See `.env.example` for all variables.
- **`request_transformer.py`** — Request/response transformation callback.
- **`fly.toml`** — Fly.io deployment config.

## Inviting Users (Email via Resend)

To invite other users from the Admin UI by email, enable the `resend_email` callback (already in `config.yaml`) and configure [Resend](https://resend.com):

1. Create a Resend account, verify your sending domain and create an API key.
2. Set these variables:
   - `RESEND_API_KEY` — the Resend API key
   - `PROXY_BASE_URL` — public URL of the proxy (e.g. `https://<app>.fly.dev`), used for links in emails; defaults to `http://0.0.0.0:4000`
   - `RESEND_FROM_EMAIL` — the From address, on the verified domain (`SMTP_SENDER_EMAIL` is only used for SMTP, not Resend)
3. Apply them:
   - Fly.io: `fly secrets set RESEND_API_KEY=re_... PROXY_BASE_URL=https://<app>.fly.dev RESEND_FROM_EMAIL=litellm@yourdomain.com`, then `fly deploy` (`config.yaml` is baked into the image)
   - Local: add them to `.env`, then `docker compose up -d` (restart alone does not reload `.env`)
4. In the Admin UI, choose which events send email under Email Settings. For the key-created email, enable "Send Email" in the key's Advanced Settings.

Emails include the API key unless `EMAIL_INCLUDE_API_KEY=false`.
