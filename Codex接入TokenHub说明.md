# Codex CLI 接入腾讯 TokenHub（macOS 本机实录）

配置日期：2026-12-15 · 机器：qi 的 MacBook Air (arm64, macOS 27.3)

## 结论

Codex CLI **不需要** claude-code-router 这类中间层。TokenHub 原生提供 `/v1/responses`，Codex 直接 `wire_api = "responses"` 直连即可。已装好并跑通对话 + 工具调用。

## 1. 安装

```bash
npm install -g --prefix "$HOME/.npm-global" @openai/codex
```

- 装到 `~/.npm-global`，绕开 root 拥有的全局目录
- `~/.zprofile` 里已有 `export PATH="$HOME/.npm-global/bin:$PATH"`，新终端直接能用
- 实测版本：`codex-cli 0.177.4`

## 2. 配置 `~/.codex/config.toml`

```toml
# Codex CLI · 腾讯 TokenHub 直连（原生 Responses 协议，无需中间层）
model = "deepseek-v4.1-flash-1017"
model_provider = "tokenhub"
model_reasoning_effort = "medium"

# 模型元数据不在 Codex 内置表里，写死真实上下文窗口，避免自动压缩过早触发
model_context_window = 1024000
model_auto_compact_token_limit = 900000

[model_providers.tokenhub]
name = "Tencent TokenHub"
base_url = "https://tokenhub.tencentmaas.com/v1"
env_key = "TOKENHUB_API_KEY"
wire_api = "responses"
```

密钥走环境变量，不落在 config.toml 里。已写入 `~/.zprofile`（权限 600）：

```bash
export TOKENHUB_API_KEY="你的 TokenHub key"
```

### 2.1 另一种写法：key 直接写进 config.toml（当前采用）

Codex 的 provider 支持 `http_headers`，可以内联静态请求头，不需要任何环境变量：

```toml
[model_providers.tokenhub]
name = "Tencent TokenHub"
base_url = "https://tokenhub.tencentmaas.com/v1"
http_headers = { Authorization = "Bearer 你的key" }
wire_api = "responses"
```

两种写法二选一，同时存在时 `http_headers` 生效、`env_key` 多余可删。已实测 `env -u TOKENHUB_API_KEY codex exec ...` 仍能正常调用。

注意：
- 这种写法是**明文密钥**，务必 `chmod 600 ~/.codex/config.toml`
- 不要把这个文件提交进 git 仓库
- 此时 `~/.zprofile` 里的 `TOKENHUB_API_KEY` 可以删掉（Claude Code 用的是 `ANTHROPIC_AUTH_TOKEN`，别删错）

## 3. 换模型：profile 用独立文件

这个版本**不支持** `[profiles.xxx]` 写在 config.toml 里，会报 "legacy profile" 错误。要用独立文件：

`~/.codex/kimi.config.toml`

```toml
model = "kimi-k3.1-pro"
model_provider = "tokenhub"
model_context_window = 1024000
```

`~/.codex/glm.config.toml`

```toml
model = "glm-5.4"
model_provider = "tokenhub"
model_context_window = 1024000
```

用法：

```bash
codex --profile kimi
codex --profile glm
```

## 4. 日常使用

```bash
codex                       # 交互式 TUI
codex "帮我重构这个函数"      # 带初始指令进 TUI
codex exec "跑一下测试"      # 非交互，适合脚本/CI
codex doctor                # 体检：配置、鉴权、上游连通性
```

非交互跑批时建议关掉审批弹窗：

```bash
codex exec --skip-git-repo-check --config 'approval_policy="never"' "你的任务"
```

## 5. 验证记录（三层都过）

| 层 | 命令 | 结果 |
|---|---|---|
| 上游 `/v1/responses` | curl 打 `tokenhub.tencentmaas.com/v1/responses` | HTTP 200，返回合法 response 对象 |
| Codex 对话 | `codex exec "只回复三个字：链路通"` | 输出「链路通」，tokens 2633 |
| 工具调用 | `codex exec --sandbox workspace-write "cat probe.txt"` | 真实执行 `/bin/zsh -lc 'cat probe.txt'`，读回文件内容 |

`codex doctor` 摘要：`18 ok · 1 idle · 2 notes · 2 warn · 0 fail degraded`，上游可达性 ✓。

## 6. 踩坑记录（都是实际撞到的）

| 现象 | 原因 | 处理 |
|---|---|---|
| 启动直接报 `wire_api = "chat" is no longer supported` | Codex 从 2026-02 起彻底移除 chat 协议 | 改用 `wire_api = "responses"`；先 curl 确认上游有 `/v1/responses` 再切 |
| `--profile kimi` 报 "legacy profile" | 0.177 版不再认 config.toml 里的 `[profiles.x]` | 拆成 `~/.codex/kimi.config.toml` |
| `model_max_output_tokens is ignored` | 这版没有这个键 | 删掉，只留 `model_context_window` |
| `Model metadata for ... not found` | 第三方模型不在内置表 | 无害；写 `model_context_window` 让上下文判定正确即可 |
| 首次请求只回了推理过程、正文为空 | 推理模型把 token 花在 `reasoning_content` | 调大 max_tokens，别卡 32 这种小值 |

## 7. 和 Claude Code 的关系

两套并存，互不干扰：

- Claude Code：`~/.claude/settings.json`，走 `tokenhub.tencentmaas.com` 的 `/v1/messages`（Anthropic 协议）
- Codex：`~/.codex/config.toml`，走同一域名的 `/v1/responses`（OpenAI Responses 协议）
- 同一个 key，两个不同的环境变量名（`ANTHROPIC_AUTH_TOKEN` / `TOKENHUB_API_KEY`）
- `~/.claude-code-router` 目前是闲置状态，Codex 这条路不需要它
