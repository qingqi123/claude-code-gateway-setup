---
name: claude-code-gateway-setup
description: 在 macOS / Windows 上安装 Claude Code（Anthropic 官方 CLI）并接入第三方或本地模型网关（腾讯 TokenHub、硅基流动、OpenRouter、vLLM、Ollama、one-api 等）。先用脚本探测上游是否原生支持 Anthropic 协议，能直连就不装中间层，只有 OpenAI-only 上游才走 claude-code-router 转换。覆盖免 sudo 全局安装、settings.json 的 model/env 配置、上游 key 与本地网关 token 的正确分离，以及 unrecognized model、npm 全局目录只读、winget 缺失、Homebrew 版本过老、能聊天但不会调用工具等报错排查。当用户要求安装 Claude Code、把它接到自己的 key / 中转站 / 本地模型、配置 model 和 key，或报模型不存在、401、404 时使用。
---

# Claude Code 接第三方网关

## 先探测，别急着装中间层

Claude Code 只讲 Anthropic Messages 协议（`POST /v1/messages`）。但很多国内网关**同时提供两种协议**，例如腾讯 TokenHub 的 `/v1/messages` 就是原生可用的，直连即可，不需要任何中间层。上来就装 router 会白白多一层故障点。

判断方法：用真实模型 id 打一次 `/v1/messages`，看返回码。

- 返回 **200**，或返回「模型不存在」这类**业务错误**（说明鉴权已通过、路由存在）→ **直连**
- 返回 **404 / 路由不存在** → 只有 OpenAI 协议，**必须**加 claude-code-router

```bash
scripts/probe_upstream.sh https://host/v1 你的key
```

## 两种模式

**direct（首选）**
```
claude → https://host（Claude Code 自动拼 /v1/messages）
```

**router（仅 OpenAI-only 上游）**
```
claude → http://127.0.0.1:3456 (ccr) → https://host/v1/chat/completions
```

router 模式下两个凭证必须分开放，混填是最常见失败原因：

- **上游 key** → `~/.claude-code-router/config.json` 的 `Providers[].api_key`
- **本地网关 token** → `~/.claude/settings.json` 的 `env.ANTHROPIC_AUTH_TOKEN`（与 `config.json` 的 `APIKEY` 一致）

## 一键安装

```bash
scripts/setup_bridge.sh --base-url https://host/v1/chat/completions \
                        --model <模型id> [--provider 名称] [--mode auto|direct|router]
```

`--mode auto` 会自动探测并选路。脚本序列：探测协议 → 免 sudo 装 Claude Code 到 `~/.npm-global` →（需要时）装 `claude-code-router@1.0.73` → 交互式读上游 key → 写 600 权限配置 → 启动网关 → 跑通对话与工具调用自检。

## 手动步骤

1. 装 Node。macOS 用官方 pkg 或 nvm；Windows 用 nodejs.org 的 msi。别指望 winget，精简版系统没有。
2. 免 sudo 装 CLI，绕开 `/usr/local/lib/node_modules` 属于 root：
   ```bash
   npm install -g --prefix "$HOME/.npm-global" @anthropic-ai/claude-code
   printf '\nexport PATH="$HOME/.npm-global/bin:$PATH"\n' >> ~/.zprofile
   ```
   写 `~/.zprofile` 而不是 `~/.zshrc`，后者在不少机器上归 root、普通用户改不了。
3. direct 模式写 `~/.claude/settings.json`（`ANTHROPIC_BASE_URL` 只到域名，**不要带 `/v1`**，否则会拼成 `/v1/v1/messages`）：
   ```json
   {
     "model": "模型id",
     "env": {
       "ANTHROPIC_BASE_URL": "https://tokenhub.tencentmaas.com",
       "ANTHROPIC_AUTH_TOKEN": "上游key",
       "ANTHROPIC_MODEL": "模型id",
       "ANTHROPIC_SMALL_FAST_MODEL": "模型id"
     }
   }
   ```
4. router 模式：装 `@musistudio/claude-code-router@1.0.73`，写 `~/.claude-code-router/config.json`（`Providers` + `Router`，`api_base_url` 用完整的 `/v1/chat/completions`），settings 里 `ANTHROPIC_BASE_URL` 填 `http://127.0.0.1:3456`、token 填 `config.json` 的 `APIKEY`。
5. `chmod 600` 所有含 key 的配置文件。

## 三层验证（缺一层都可能白装）

```bash
# 1 上游直连：先排掉 key 和模型 id 的问题
curl -sS https://host/v1/models -H "Authorization: Bearer $KEY"

# 2 网关 + 对话
claude -p "只回复三个字：链路通" --output-format text < /dev/null

# 3 工具调用（Agent 能力关键，最常出问题的一步）
claude -p "用 Bash 执行 cat probe.txt 并只回答文件内容" --allowedTools "Bash(cat:*)" --output-format text < /dev/null
```

## 高频报错

| 现象 | 原因 | 处理 |
|---|---|---|
| `doesn't recognize the model "X", assumes 1m tokens` | 模型 id 不在内置表 | 无害警告；上下文确实 1M 就忽略 |
| 401 `API Key does not exist` | token 还留着本地占位值，或上游 key 填错字段 | 直连填上游 key；router 模式填本地 token |
| 404 / `not_found` | OpenAI 端点直连，或 base 多带了 `/v1` | 改走 router；或去掉 `/v1` |
| `EACCES` | 全局目录属于 root | 用 `--prefix "$HOME/.npm-global"` |
| `command not found: claude` | PATH 未生效 | 写 `~/.zprofile` 后新开终端 |
| `winget 不是内部或外部命令` | 系统缺 App Installer | 官网下 Git / Node 安装包 |
| `unknown or unsupported macOS version` | brew 过老（如 3.3.3） | 重装 brew，或改用 nvm / 官方 pkg |
| 能聊但不会调用工具 | 上游未开 tool calling | 本地 vLLM 加 `--enable-auto-tool-choice --tool-call-parser hermes` |
| `ccr -v` 报 No available models | config.json 缺 Provider | 补 `Providers` 与 `Router.default` |

## 注意

- 推理模型响应里带 `reasoning_content` 或 `thinking` 块，直连时由网关自行处理；router 模式 ccr 已转好，自写代理要自己剥。
- 模型 id 必须和 `/v1/models` 返回的 `id` 完全一致，大小写、连字符、日期后缀都不能改。
- 网关卡住时优先怀疑：上游 key 与本地 token 放反、base 多带 `/v1`、网关没起。