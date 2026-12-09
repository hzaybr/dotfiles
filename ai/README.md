# AI Configuration

Portable user-level defaults shared by Antigravity CLI, Claude Code, Codex, and
GitHub Copilot CLI.

## Structure

- `instructions.md` contains the shared global instructions.
- `mcp-servers.json` is the source of truth for shared MCP servers.
- `skills/` contains reusable workflows shared across supported clients.
- `antigravity/` contains Antigravity CLI settings and status-line script.
- `claude/` contains Claude Code settings and status-line script.
- `codex/config.toml` contains portable Codex defaults.

## Installation Model

The root install script copies or generates AI client files under each user's
configuration directory. AI configuration is never symlinked because clients
may update their settings at runtime.

Repository files are portable baselines. Authentication, secrets, project
trust, history, sessions, logs, caches, databases, onboarding state, and other
machine-local runtime data remain outside this repository.

Claude plugin enablement is intentionally not managed globally. Install or
enable language integrations only where they are useful.

## MCP Servers

`mcp-servers.json` currently configures:

- Playwright through `npx`.
- Figma through its remote HTTP endpoint.

Do not store raw secrets in this repository.

## Dependencies

- `git` and `jq` are required by the status-line scripts.
- Node.js and `npx` are required for the Playwright MCP server.

Only install dependencies for the clients and MCP servers you use.
