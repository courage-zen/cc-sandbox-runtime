# Glossary

- **custom_args 注入 (custom_args injection)** — multica 把每个 agent 配置里的 `custom_args` 原样追加到 Claude Code 的 argv。任何能在 multica 面板上改这个字段的租户，都等于能向宿主侧 claude 进程注入命令行参数。是 2026-12-31 事件的攻击向量。

- **守卫 wrapper (guard wrapper)** — 插在 multica daemon 与真实 claude 二进制之间的一层 argv 过滤器（`claude-guard`），通过 `MULTICA_CLAUDE_PATH` 生效。它不改变任务语义，只对 argv 做放行/剥离。

- **daemon 协议参数 (daemon protocol flags)** — multica daemon 自己为驱动任务而传入的固定参数集合（`-p`、`--output-format stream-json`、`--permission-mode bypassPermissions`、`--mcp-config <tmp>` 等）。守卫对它们无条件放行（值形参数做精确校验），与租户可注入的 custom_args 相对。

- **剥离 (strip)** — 守卫的拦截动作：把命中的 flag（及其值 token）从 argv 中移除并记录日志，任务继续执行。区别于"拒绝"（exit 非零终止任务）——当前守卫只剥离，不拒绝。

- **发现变量 (discovery vars)** — Claude Code 启动时读取、用于定位自身配置/插件/shell/设置文件的环境变量（`CLAUDE_CONFIG_DIR`、`XDG_CONFIG_HOME`、`CLAUDE_CODE_MANAGED_SETTINGS_PATH`、`CLAUDE_CODE_PLUGIN_DIRS`、`CLAUDE_CODE_SHELL_PREFIX` 等）。与 loader 劫持变量（`NODE_OPTIONS`、`LD_PRELOAD`、`BASH_ENV`）同属 custom_env 的攻击面，守卫在 exec 前全部 unset。路由变量（`ANTHROPIC_BASE_URL` 等 cc-proxy 路由所需）不在其列。

- **pod 日志副本 (pod-log copy)** — 守卫日志的防篡改副本：写到 `/proc/1/fd/1`（容器日志管道，kubelet 收集，agent 用户不可回改）。与 stderr（daemon 有界缓冲）和本地文件（agent 可改写，仅排障用）并列的第三档日志输出。

- **last-wins** — 守卫对 `--settings`/`--mcp-config` 的去重规则：daemon 把自己的合法值追加在 custom_args 之后，出现重复 flag 时只保留最后一份（即 daemon 的那份），先前的合法副本从 out 数组中按索引摘除。

- **claude-guard** — 本仓库 `guard/claude-guard`，镜像内安装为 root 属主 0755 的 `/opt/claude-guard/claude-guard`，未知 flag 默认拒绝（default-deny）。
