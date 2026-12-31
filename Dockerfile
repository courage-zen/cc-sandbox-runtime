# Stage 1: download multica
FROM alpine:3.20 AS multica-downloader
ARG MULTICA_VERSION
ARG TARGETARCH
ARG ARCH=${TARGETARCH}
RUN mkdir -p /out && \
    apk add --no-cache curl tar && \
    case "${ARCH}" in \
    amd64) ARCH="amd64" ;; \
    arm64) ARCH="arm64" ;; \
    *)     ARCH="amd64" ;; \
    esac && \
    curl -L -o /out/multica.tar.gz "https://github.com/multica-ai/multica/releases/download/v${MULTICA_VERSION}/multica-cli-${MULTICA_VERSION}-linux-${ARCH}.tar.gz" && \
    tar -xzf /out/multica.tar.gz -C /out && \
    chmod +x /out/multica && \
    rm /out/multica.tar.gz

# multica-stdio-mcp-proxy and cc-proxy come from private GitHub releases:
# build.sh / CI download them with authenticated gh into binaries/ before
# docker build, so the Dockerfile only COPYs them (no token in any layer).

# Stage 2: Install Claude Code via npm (+ srt, opt-in sandbox CLI)
FROM node:22-bookworm-slim AS claude-install
ARG CLAUDE_CODE_VERSION
ARG SRT_VERSION
RUN npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" && \
    npm install -g "@anthropic-ai/sandbox-runtime@${SRT_VERSION}"

# Stage 3: final image
FROM node:22-bookworm-slim
ARG TARGETARCH
# bubblewrap/socat/ripgrep: Claude Code sandbox runtime dependencies
# (bwrap = filesystem+network isolation, socat = network relay, rg = /sandbox dependency)
# bwrap is pinned to 0.8.0-2+deb12u1 and must NOT float to the bookworm-security
# 0.12.0 backport (CVE-2026-87766, DLA-4998-1): that build is compiled with
# -Dassume_kernel=5.10.0, which compiles out the pre-openat2 fallback, so on
# kernels without openat2 (the cluster runs 4.19.90 arm64) every sandbox launch
# dies with "bwrap: Can't open source ...: Function not implemented" — including
# Claude Code's own sandbox and srt. srt declares >=0.5.0 as fully supported.
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        git ca-certificates curl sudo openssh-client \
        bubblewrap=0.8.0-2+deb12u1 socat ripgrep && \
    rm -rf /var/lib/apt/lists/* && \
    useradd -m -s /bin/bash agent
COPY binaries/${TARGETARCH}/cc-proxy /usr/local/bin/cc-proxy
COPY binaries/${TARGETARCH}/multica-stdio-mcp-proxy /usr/local/bin/multica-stdio-mcp-proxy
COPY --from=multica-downloader /out/multica /usr/local/bin/multica
COPY --from=claude-install /usr/local/lib/node_modules/@anthropic-ai/claude-code \
                          /usr/local/lib/node_modules/@anthropic-ai/claude-code
COPY --from=claude-install /usr/local/lib/node_modules/@anthropic-ai/sandbox-runtime \
                          /usr/local/lib/node_modules/@anthropic-ai/sandbox-runtime
RUN ln -sf /usr/local/lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe /usr/local/bin/claude && \
    ln -sf /usr/local/lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe /usr/local/bin/claude-code && \
    ln -sf /usr/local/lib/node_modules/@anthropic-ai/sandbox-runtime/dist/cli.js /usr/local/bin/srt
# claude-guard: MULTICA_CLAUDE_PATH wrapper (custom_args argv filter, see
# guard/claude-guard). Installed root-owned 0755 in a root-owned dir so the
# agent user (uid 1001) cannot modify it; entrypoint.sh points the daemon at
# it via MULTICA_CLAUDE_PATH.
COPY guard/claude-guard /opt/claude-guard/claude-guard
RUN mkdir -p /opt/claude-guard && \
    chmod 0755 /opt/claude-guard /opt/claude-guard/claude-guard && \
    test "$(stat -c %u /opt/claude-guard/claude-guard)" = "0" && \
    test "$(stat -c %a /opt/claude-guard/claude-guard)" = "755"
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh && \
    mkdir -p /home/agent/wiki /home/agent/.claude/skills && \
    git config --system credential.helper store && \
    git config --system user.name agent && \
    git config --system user.email agent@container && \
    chown -R agent:agent /home/agent
# Non-root by default: K8s securityContext (runAsNonRoot) and Docker non-privileged
# runs rely on this; entrypoint.sh no longer has a root/su branch.
USER agent
WORKDIR /home/agent
ENTRYPOINT ["/entrypoint.sh"]
