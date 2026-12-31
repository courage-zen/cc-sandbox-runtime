# Glossary

- **custom_args 注入 (custom_args injection)** — multica 把每个 agent 配置里的 `custom_args` 原样追加到 Claude Code 的 argv。任何能在 multica 面板上改这个字段的租户，都等于能向宿主侧 claude 进程注入命令行参数。是 2026-12-31 事件的攻击向量。

- **守卫 wrapper (guard wrapper)** — 插在 multica daemon 与真实 claude 二进制之间的一层 argv 过滤器（`claude-guard`），通过 `MULTICA_CLAUDE_PATH` 生效。它不改变任务语义，只对 argv 做放行/剥离。

- **daemon 协议参数 (daemon protocol flags)** — multica daemon 自己为驱动任务而传入的固定参数集合（`-p`、`--output-format stream-json`、`--permission-mode bypassPermissions`、`--mcp-config <tmp>` 等）。守卫对它们无条件放行（值形参数做精确校验），与租户可注入的 custom_args 相对。

- **剥离 (strip)** — 守卫的拦截动作：把命中的 flag（及其值 token）从 argv 中移除并记录日志，任务继续执行。区别于"拒绝"（exit 非零终止任务）——当前守卫只剥离，不拒绝。

- **claude-guard** — 本仓库 `guard/claude-guard`，镜像内安装为 root 属主 0755 的 `/opt/claude-guard/claude-guard`，未知 flag 默认拒绝（default-deny）。
