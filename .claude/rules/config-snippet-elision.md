---
title: Mark Elisions in Config Snippets
impact: HIGH
paths:
  - "**/*.md"
---

# Mark Elisions in Config Snippets

When documentation shows part of an existing config file, mark what was left out with a comment ellipsis or show only the fragment being added. A snippet printed as a complete object invites copy-paste, and every key it silently omits is deleted from the reader's working file.

## Incorrect

Rendered as a whole `devcontainer.json`, so pasting it drops the `features`, `mounts` and `DOCKER_MCP_SERVER` entries the real file has.

```jsonc
{
  "name": "Agent Sandbox",
  "image": "neolabhq/sandbox:latest",
  "containerEnv": {
    "CLAUDE_CODE_OAUTH_TOKEN": "${localEnv:CLAUDE_CODE_OAUTH_TOKEN}",
    "ANTHROPIC_BASE_URL": "http://host.docker.internal:4000"
  }
}
```

## Correct

The ellipsis comments say "keep what is already here", so the reader adds instead of replacing.

```jsonc
{
  // ...existing keys unchanged (image, features, mounts, customizations)...
  "runArgs": ["--add-host=host.docker.internal:host-gateway"],
  "containerEnv": {
    // ...existing entries unchanged...
    "ANTHROPIC_BASE_URL": "http://host.docker.internal:4000"
  }
}
```
