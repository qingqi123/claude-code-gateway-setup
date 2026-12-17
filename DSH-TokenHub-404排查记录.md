# DSH 接入腾讯 TokenHub 报 404 排查记录

> 环境：macOS，DeepSeek Harness（DSH）桌面版
> 模型：`deepseek-v4-pro-202606`（TokenHub 广州站）
> 记录时间：2026-12-17

---

## 一、现象

在 DSH 里发消息直接失败，报错原文：

```
DeepSeek Messages request failed (404)
HTTP_404
```

当前配置（`~/.dsh/profiles/desktop/cordis.patch.yml`）：

```yaml
- id: llm-deepseek
  name: "@deepseek-ai/dsh-llm-deepseek-api-key"
  config:
    baseURL: https://tokenhub.tencentmaas.com/v1/chat/completions
    models:
      - id: deepseek-v4-pro-202606
        name: deepseek-v4-pro-202606
```

也就是把 OpenAI 兼容协议用的完整接口地址，当成了 provider 的 `baseURL` 填进来。

---

## 二、根因

### 1. DSH 的 DeepSeek provider 走的是 Anthropic Messages 协议

报错文案 `DeepSeek Messages request failed` 中的 `Messages` 就来自这个协议。请求头里也能看到证据：

```
anthropic-version: 2023-06-01
```

请求地址不是配置里写什么就用什么，而是由源码里的 `messagesApiRoot()` 规范化后再拼 `/messages`：

```ts
// dsh-llm-deepseek/src/messages-api.ts
export function messagesApiRoot(baseURL: string): string {
  const base = baseURL.replace(/\/+$/u, '')
  return new URL(base).pathname.endsWith('/v1') ? base : `${base}/v1`
}

// dsh-llm-deepseek/src/adapter.ts
const messagesURL = `${messagesApiRoot(connection.baseURL)}/messages`
```

规则是：**path 以 `/v1` 结尾就原样使用，否则自动补 `/v1`**，最后统一追加 `/messages`。

### 2. 于是实际请求的地址是

```
https://tokenhub.tencentmaas.com/v1/chat/completions/v1/messages
```

TokenHub 上根本不存在这条路径，因此返回 `404 page not found`。

关键点：`baseURL` 应该填**协议根**（到 `/v1` 为止），而不是某个具体接口的完整 URL。`/v1/chat/completions` 是 OpenAI 协议的路径，填进来会被再补一层 `/v1/messages`。

### 3. 与 Key、模型无关

同一把 Key 直接打正确的地址是通的，说明鉴权、额度、模型开通都没问题。问题纯粹在 URL 拼接。

---

## 三、验证过程（三组对照实验）

用配置文件里现有的 `DEEPSEEK_API_KEY` 直接 curl 三个地址，请求体为最小的 Anthropic Messages 结构：

| # | 请求地址 | 鉴权头 | 结果 |
|---|---|---|---|
| A | `https://tokenhub.tencentmaas.com/v1/messages` | `x-api-key` | **200**，正常返回 `thinking` + `text` |
| B | `https://tokenhub.tencentmaas.com/v1/messages` | `Authorization: Bearer` | **200**，正常返回 |
| C | `https://tokenhub.tencentmaas.com/v1/chat/completions/v1/messages` | `x-api-key` | **404 page not found** |

A、B 都成功意味着：TokenHub 虽然文档写的 Anthropic 路径用 `x-api-key`，但 `Authorization: Bearer` 同样被接受，所以**不需要改鉴权头**，只需要改 `baseURL`。

复现用的命令：

```bash
KEY=$(awk '/^  DEEPSEEK_API_KEY:/{print $2}' ~/.dsh/.credentials.yaml)

curl -s -w "\n%{http_code}\n" https://tokenhub.tencentmaas.com/v1/messages \
  -H "x-api-key: $KEY" \
  -H "anthropic-version: 2023-06-01" \
  -H "content-type: application/json" \
  -d '{"model":"deepseek-v4-pro-202606","max_tokens":16,"messages":[{"role":"user","content":"hi"}]}'
```

---

## 四、解决办法

### 改一行：`baseURL` 去掉多余的 `/chat/completions`

文件：`~/.dsh/profiles/desktop/cordis.patch.yml`

修改前：

```yaml
    baseURL: https://tokenhub.tencentmaas.com/v1/chat/completions
```

修改后：

```yaml
    baseURL: https://tokenhub.tencentmaas.com/v1
```

完整条目：

```yaml
- id: llm-deepseek
  name: "@deepseek-ai/dsh-llm-deepseek-api-key"
  config:
    baseURL: https://tokenhub.tencentmaas.com/v1
    models:
      - id: deepseek-v4-pro-202606
        name: deepseek-v4-pro-202606
- id: agent-default-model
  name: "@deepseek-ai/dsh-agent-default-model"
  config:
    provider: deepseek-official
    model: deepseek-v4-pro-202606
```

改完之后，DSH 实际请求的地址是：

```
https://tokenhub.tencentmaas.com/v1/messages
```

与验证实验 A 完全一致，即已确认可用的地址。

### 生效方式

**完全退出 DSH 再重新打开**（不是关窗口，要退出进程）。DSH 的配置由 bundle 层 + `cordis.patch.yml` 组合而成，只在启动时加载，热改不生效。

---

## 五、改完后的确认与后续排错

### 1. 确认文件真的改了

```bash
sed -n '23,29p' ~/.dsh/profiles/desktop/cordis.patch.yml
```

应看到 `baseURL: https://tokenhub.tencentmaas.com/v1`。

如果编辑器里还显示旧行，多半是修改前的缓存视图，重新打开或刷新文件即可。

### 2. 注意设置页可能覆盖文件

如果 DSH 的图形设置页里也显示了 `baseURL`，请在那里一并改成 `/v1` 再保存，否则下次在 UI 里保存设置可能把旧值写回文件。

### 3. 报错码含义对照

| 报错 | 含义 | 处理方向 |
|---|---|---|
| `404` | 路径不存在 | 就是这次的 URL 拼接问题 |
| `401` / `401002` | Key 无效，或 Key 与站点不匹配 | 广州站与新加坡站 Key 不互通，检查 Key 归属站点 |
| `402` / `402xxx` | 模型服务未开通或额度不足 | 去控制台开通对应模型，与协议支持无关 |
| `429` / `429xxx` | 触发限流 | 按 `Retry-After` 指数退避重试 |

---

## 六、背景知识：TokenHub 的接口结构

TokenHub 的三种协议共用同一组 Base URL，只切换路径，所以 `baseURL` 只需写到 `/v1`：

| 协议 | 路径 | 鉴权 |
|---|---|---|
| OpenAI Chat Completions | `/v1/chat/completions` | `Authorization: Bearer` |
| OpenAI Responses | `/v1/responses` | `Authorization: Bearer` |
| Anthropic Messages | `/v1/messages` | `x-api-key` |

Base URL（按地域二选一）：

```
广州：https://tokenhub.tencentmaas.com/v1
新加坡：https://tokenhub-intl.tencentmaas.com/v1
```

`model` 必须填 TokenHub 侧的模型 ID，例如 `deepseek-v4-pro-202606`、`deepseek-v4.1-flash`。填 DeepSeek 官方命名可能因为未开通而返回 402。

参考：腾讯云《大模型服务平台 TokenHub 语言模型调用概览》
https://cloud.tencent.com/document/product/1823/130079

---

## 七、一句话总结

`baseURL` 填错了层级：DSH 会自动补 `/v1` 再拼 `/messages`，所以只能填到 `/v1`；填成 OpenAI 的完整路径 `/v1/chat/completions` 会被拼成 `/v1/chat/completions/v1/messages`，从而 404。改成 `https://tokenhub.tencentmaas.com/v1` 并重启 DSH 即可。
