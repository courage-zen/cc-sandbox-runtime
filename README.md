# cc-sandbox-runtime

Docker image for running AI coding agents (claude-code) with unified cloud
infrastructure via [multica](https://github.com/multica-ai/multica), with the
Claude Code native sandbox (bubblewrap + socat + ripgrep) built in.

> Migrated from [agents-with-multica](https://github.com/courage-zen/agents-with-multica)
> (private) — the base image build system and sandbox documentation, first
> release v1.0.0.

## Image

| Image | GHCR |
|---|---|
| cc-sandbox-runtime | `ghcr.io/courage-zen/cc-sandbox-runtime:<tag>` |

Tags follow the pattern `<version>-<arch>` / `latest-<arch>` where `<arch>`
is `amd64` or `arm64`:

```
ghcr.io/courage-zen/cc-sandbox-runtime:1.0.0-arm64
ghcr.io/courage-zen/cc-sandbox-runtime:latest-amd64
```

## Usage

Requires both cc-proxy config (volume mount) and multica config (volume mount):

```sh
docker run -d \
  -v /path/to/cc-proxy-config.yaml:/home/agent/.cc-proxy/config.yaml:ro \
  -v /path/to/multica-config.json:/etc/multica/config.json:ro \
  -e MULTICA_AGENT_RUNTIME_NAME="my-agent" \
  --cap-drop ALL \
  ghcr.io/courage-zen/cc-sandbox-runtime:latest-amd64
```

See `config/run.sh.example` for the full hardened deployment template
(non-privileged, `--cap-drop ALL`, custom seccomp profile).

### Environment Variables

| Variable | Required | Description |
|---|---|---|
| `MULTICA_AGENT_RUNTIME_NAME` | No | Display name for this runtime (default: `Docker`) |
| `MULTICA_DAEMON_DEVICE_NAME` | No | Device name for the multica daemon (default: `Docker`) |
| `GIT_TOKEN` | No | Git token; entrypoint writes `~/.git-credentials` then unsets it |
| `GIT_HOST` | No | Git host for the credential line (used with `GIT_TOKEN`) |

The container runs as non-root `agent` (uid 1001). cc-proxy listens on
`127.0.0.1:15721` (unprivileged port), multica daemon connects to the server
configured in the mounted config.

## Sandbox

The image ships the Claude Code native sandbox runtime dependencies
(bubblewrap, socat, ripgrep). Enable the per-command sandbox via
`~/.claude/settings.json` (the `sandbox` block: `enabled`,
`failIfUnavailable`, `network.allowedDomains`, `credentials` deny rules).

For managed-settings (deployment-owned settings that agents cannot override
— permissions deny rules, sandbox enforcement, credential denial), mount a
ConfigMap at `/etc/claude-code` with key `managed-settings.json`; Claude
Code reads that path by default. See `config/managed-settings.example.json`
for the hardened baseline: cross-tenant session reads denied
(`Read(//home/agent/.claude/projects/**)`), git excludedCommands emptied,
`/var/run/secrets` + `/etc/multica` denied, credential files/env denied.
The guard's env sanitization keeps agents from redirecting this file via
`CLAUDE_CODE_MANAGED_SETTINGS_PATH`.

## claude-guard (custom_args argv filter)

The multica daemon assembles each Claude task's argv from the agent's
`custom_args` and execs whatever `MULTICA_CLAUDE_PATH` points at.
`entrypoint.sh` exports `MULTICA_CLAUDE_PATH=/opt/claude-guard/claude-guard`
(root-owned 0755, agent-unwritable) so every launch passes the guard:

- Daemon protocol flags pass; daemon-owned value flags pass only validated
  values (`--settings` shape-checked to the daemon's runtime-skill file,
  `--mcp-config` to the daemon's 0600 `/tmp` file, `--resume` bounded to the
  current task's session dir, `--permission-mode`/`--disallowedTools`/
  `--output-format` exact values). Duplicate `--settings`/`--mcp-config` are
  last-wins so the daemon's copy (appended after custom_args) is the one that
  survives.
- Dangerous flags (`--add-dir`, `--plugin-dir`, `--system-prompt*`,
  `--dangerously-skip-permissions`, ...) are stripped and logged.
- Unknown flags are **default-deny**: a flag introduced by a future Claude
  Code upgrade only takes effect after being added to the guard's pass lists.
  When bumping `claude_code.version`, re-check the guard against the CLI's
  new flags.
- Dangerous env vars are unset before exec: loader/interpreter hijack vars
  (`NODE_OPTIONS`, `LD_PRELOAD`, `BASH_ENV`, ...) and the Claude Code
  discovery vars (`CLAUDE_CONFIG_DIR`, `XDG_CONFIG_HOME`,
  `CLAUDE_CODE_MANAGED_SETTINGS_PATH`, `CLAUDE_CODE_PLUGIN_DIRS`,
  `CLAUDE_CODE_SHELL_PREFIX`, ...) that custom_env could use to redirect CC
  to attacker-controlled config/plugins/shells. `ANTHROPIC_*` routing vars
  are kept.

Strip events log to stderr, `/home/agent/.claude-guard.log` (best-effort
local copy the agent can rewrite), and `/proc/1/fd/1` — the container log
pipe, which kubelet retains and the agent cannot rewrite. Regression tests:
`tests/claude-guard.test.sh` (runs on the host with
`bash tests/claude-guard.test.sh`, and in CI inside the built image as
uid 1001).

Deployments that mounted a previous ConfigMap-based guard at
`/opt/claude-guard` should remove that volume: it shadows the in-image copy.

## Configuration

### Private release dependencies

`courage-zen/cc-proxy` and `courage-zen/multica-stdio-mcp-proxy` are private.
Local builds download them with the authenticated GitHub CLI before Docker
builds the image:

```sh
gh release download v0.4.1 -R courage-zen/cc-proxy \
  -p cc-proxy-amd64 -O binaries/amd64/cc-proxy
gh release download v0.1.0 -R courage-zen/multica-stdio-mcp-proxy \
  -p multica-stdio-mcp-proxy-linux-amd64 -O binaries/amd64/multica-stdio-mcp-proxy
```

CI uses the `CC_PROXY_TOKEN` repository secret — one token with
`Contents: Read` access to both private repositories. `build.sh` performs the
same downloads automatically from `versions.yaml`.

### cc-proxy config

Mount a cc-proxy `cc-proxy-config.yaml` at `/home/agent/.cc-proxy/config.yaml:ro`.
See `config/cc-proxy-config.example.yaml`. The image starts a local
[cc-proxy](https://github.com/courage-zen/cc-proxy) relay on `127.0.0.1:15721`;
set the agent's `ANTHROPIC_BASE_URL=http://127.0.0.1:15721` (e.g. via multica
web dashboard `custom_env`) to route claude-code traffic through it.

### multica config

Mount a multica config at `/etc/multica/config.json:ro`. See
`config/multica-config.example.json`.

## Local Build

```sh
./build.sh [<arch>]
```

- `arch` — Target architecture: `amd64` or `arm64` (default: `amd64`)

The script reads versions from `versions.yaml`, downloads private release
binaries via `gh`, and tags the image `cc-sandbox-runtime:<version>-<arch>`.

## Version Management

Component versions are pinned in `versions.yaml`. To release a new version:

1. Bump `project.version` (and component versions as needed) in `versions.yaml`
2. Commit + push to main → CI builds and pushes both arches to GHCR
3. Tag and push:
   ```
   git tag v{project.version}
   git push origin v{project.version}
   ```
4. CI creates the GitHub Release with `cc-sandbox-runtime-<arch>.tar.gz` assets
