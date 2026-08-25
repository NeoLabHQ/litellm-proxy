---
title: Never Default a Secret in Compose Interpolation
impact: CRITICAL
paths:
  - "**/docker-compose*.yml"
  - "**/docker-compose*.yaml"
  - "**/compose*.yml"
---

# Never Default a Secret in Compose Interpolation

Use `${VAR:?message}` for passwords, keys and tokens, never `${VAR:-fallback}`. A `:-` default makes a missing secret start the stack successfully with a value that is published in the repository — the deployment looks healthy while running on a credential any reader of the compose file already knows. `:?` fails the `docker compose up` with a message naming the variable.

## Incorrect

The fallback is applied on both sides, so the services agree and everything starts. Nothing signals that the database is protected by the string `litellm`.

```yaml
services:
  litellm:
    environment:
      DATABASE_URL: postgresql://${POSTGRES_USER:-litellm}:${POSTGRES_PASSWORD:-litellm}@postgres:5432/litellm
  postgres:
    environment:
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:-litellm}
```

## Correct

Non-secret values keep their convenience defaults; the password must be supplied or the stack refuses to come up.

```yaml
services:
  litellm:
    environment:
      DATABASE_URL: postgresql://${POSTGRES_USER:-litellm}:${POSTGRES_PASSWORD:?set POSTGRES_PASSWORD in .env}@postgres:5432/litellm
  postgres:
    environment:
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?set POSTGRES_PASSWORD in .env}
```
