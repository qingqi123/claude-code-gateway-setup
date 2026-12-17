# Orca 里 DSH 报 Authentication Fails 排查记录

> 环境：macOS，Orca 1.4.312 + DeepSeek Harness（DSH）CLI
> 现象：在 Orca 里发消息失败
> 记录时间：2026-12-17
> 关联文档：《DSH 接入 TokenHub 报 404 排查记录》

---

## 一、现象

在 Orca（版本 1.4.312）里使用 DeepSeek 模型发消息，报错：

```
Authentication Fails, Your api key: ****Itjq is invalid
(request_id: b950d7ec-9789-4fef-aea5-b16a45891a78)
```

注意两点：

- 这是 **401 认证错误**，不是之前的 404 路径错误；
- 报错文案是 DeepSeek **官网 API** 的原始错误格式，说明请求打到了 `api.deepseek.com`。

---

## 二、根因：Orca 用的是 acp profile，不是 desktop

### 1. 之前修的是另一份配置

排查 404 时修的是：

```
~/.dsh/profiles/desktop/cordis.patch.yml      ← DSH 自己的图形界面用
```

而 Orca 根本不用它。从进程列表可以看到 Orca 是这样拉起 DSH 的：

```
/Applications/Orca.app/Contents/MacOS/orca-provider-exec -- ... \
  /Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh \
  --profile acp \
  --patch "/Users/qiqi/Library/Application Support/orca/acp-instructions-folders/.../orca-instructions.patch.json"
```

也就是 **`--profile acp`**。

### 2. acp profile 的 patch 层是空的

```
~/.dsh/profiles/acp/cordis.patch.yml

# Your patch layer for this dsh profile...
[]
```

patch 为空 → 插件按 bundle 默认值运行。`@deepseek-ai/dsh-base` 里 `llm-deepseek` 这一项是：

```yaml
- id: llm-deepseek
  name: '@deepseek-ai/dsh-llm-deepseek-api-key'
```

**只有插件名，没有 config**，因此 `baseURL` 取默认值 `https://api.deepseek.com/anthropic`。

### 3. Key 是 TokenHub 的

`~/.dsh/.credentials.yaml` 里的 `DEEPSEEK_API_KEY` 是腾讯云 TokenHub 的 Key（结尾 `Itjq`）。TokenHub 的 Key 在 DeepSeek 官网一律无效。

实测同一把 Key：

| 端点 | 结果 |
|---|---|
| `https://tokenhub.tencentmaas.com/v1/messages` | 200，正常 |
| `https://api.deepseek.com/v1/chat/completions` | 401，`Authentication Fails, Your api key: ****Itjq is invalid` |

复现命令：

```bash
KEY=$(awk '/^  DEEPSEEK_API_KEY:/{print $2}' ~/.dsh/.credentials.yaml)

curl -s -w "\nHTTP %{http_code}\n" https://api.deepseek.com/v1/chat/completions \
  -H "Authorization: Bearer $KEY" \
  -H "content-type: application/json" \
  -d '{"model":"deepseek-v4-pro","max_tokens":8,"messages":[{"role":"user","content":"hi"}]}'
```

输出与 Orca 报错逐字一致。

### 4. 附带证据

Orca 的模型目录缓存（`~/Library/Application Support/orca/agent-model-catalog.db`，值为 zstd 压缩）里，dsh 条目的模型是这样的：

```json
{"id":"[\"deepseek-official\",\"deepseek-v4-pro\"]","label":"DeepSeek-V4-Pro (DeepSeek API)"}
```

标注 "DeepSeek API"，且模型 ID 是官网命名 `deepseek-v4-pro`，而不是 TokenHub 的 `deepseek-v4-pro-202606`。说明这条链路上完全没有 TokenHub 配置。

---

## 三、解决办法

### 写入 `~/.dsh/profiles/acp/cordis.patch.yml`

```yaml
- id: llm-deepseek
  name: "@deepseek-ai/dsh-llm-deepseek-api-key"
  config:
    baseURL: https://tokenhub.tencentmaas.com/v1
    models:
      - id: deepseek-v4-pro-202606
        name: deepseek-v4-pro-202606
      - id: deepseek-v4.1-flash-1017
        name: deepseek-v4.1-flash-1017
- id: agent-default-model
  name: "@deepseek-ai/dsh-agent-default-model"
  config:
    provider: deepseek-official
    model: deepseek-v4-pro-202606
- id: acp
  config:
    provider: deepseek-official
    model: deepseek-v4-pro-202606
```

### 为什么必须改三条

| 条目 | 作用 | 不改的后果 |
|---|---|---|
| `llm-deepseek` | 指定 TokenHub 端点和可用模型列表 | 仍打官网，401 |
| `agent-default-model` | 新会话的默认模型 | 默认模型不在 TokenHub 目录里 |
| `acp` | ACP 会话初始模型 | acp bundle 默认写死 `deepseek-v4-flash`，TokenHub 上不存在该模型，第一步就失败 |

其中 `acp` 这条最容易漏：bundle 自带配置是

```yaml
- id: acp
  name: '@deepseek-ai/dsh-acp'
  config:
    provider: deepseek-official
    model: deepseek-v4-flash
```

`deepseek-v4-flash` 是官网模型名，TokenHub 的对应项是 `deepseek/deepseek-flash` 或 `deepseek-v4.1-flash-1017`。

### 生效方式

**完全退出 Orca 再重新打开**。Orca 是 DSH 的宿主进程，DSH 子进程由它在启动时拉起，配置只在子进程启动时读取，热改无效。

---

## 四、确认与排错

### 1. 校验 YAML 合法

```bash
/Applications/anaconda3/bin/python -c "
import yaml
d = yaml.safe_load(open('/Users/qiqi/.dsh/profiles/acp/cordis.patch.yml'))
print([e.get('id') for e in d])
"
```

应输出 `['llm-deepseek', 'agent-default-model', 'acp']`。

### 2. 确认 Orca 拉起的子进程仍在用 acp profile

```bash
ps -Ao pid,args | grep "dsh --profile acp" | grep -v grep
```

### 3. 报错含义对照

| 报错 | 含义 | 处理方向 |
|---|---|---|
| `Authentication Fails ... is invalid` | 请求打到了官网，但 Key 是 TokenHub 的 | 改 baseURL，就是本次问题 |
| `404 page not found` | 路径拼接错误 | baseURL 只写到 `/v1` |
| `402` / `402xxx` | TokenHub 上该模型未开通 | 去控制台开通对应模型 |
| `401002` | TokenHub Key 无效或站点不匹配 | 广州站与新加坡站 Key 不互通 |

---

## 五、两套配置对照（重点）

DSH 会按 profile 分别加载配置，互不影响：

| profile | 路径 | 谁在用 |
|---|---|---|
| `desktop` | `~/.dsh/profiles/desktop/cordis.patch.yml` | DSH 桌面客户端自己的界面 |
| `acp` | `~/.dsh/profiles/acp/cordis.patch.yml` | Orca 等通过 ACP 协议驱动的宿主 |

所以改端点时必须**两边都改**，否则就会出现"DSH 里能用、Orca 里 401"这种状态。

如果希望一劳永逸，也可以把这段配置抽成一个公共 patch 文件，然后两个 profile 都用 `--patch` 引用同一份；但要注意 Orca 自己会额外传一个 `--patch`，顺序是 bundle → 本 profile 的 `cordis.patch.yml` → 命令行 `--patch` 覆盖层，后加载的优先。

---

## 六、一句话总结

Orca 用 `--profile acp` 启动 DSH，而 acp 配置是空的，于是带着 TokenHub 的 Key 去请求了 DeepSeek 官网，得到 401。把 TokenHub 的 `baseURL`、模型列表和 acp 默认模型写进 `~/.dsh/profiles/acp/cordis.patch.yml`，重启 Orca 即可。
