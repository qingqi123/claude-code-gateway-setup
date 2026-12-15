---
name: obs-ai-live-host
description: 用 AI 带货主播控制 OBS：读取客户留言，识别 T恤、毛衣、衬衫与价格/尺码/颜色/材质/发货/库存意图，切换互斥媒体源、重启播放并把主播回复写入 OBS 字幕。适用于复现、运行或排查 /Users/qiqi/my_code/ai-live-host 的 Python 控制链路、OBS WebSocket 4455 连接、媒体源映射、文字源、dry-run 与单元测试。不适用于 Claude Code 网关配置。
---

# OBS AI 带货主播

## 目标

根据客户留言完成一次带货响应：

```text
客户留言
  -> host_brain.respond()
  -> HostReply(product / intent / text)
  -> ObsController.switch_media(product, restart=商品是否变化)
  -> ObsController.set_reply_text(text)
  -> OBS 虚拟摄像机 Program
  -> 抖音直播伴侣
```

核心要求来自 `/Users/qiqi/my_code/run.md`：OBS WebSocket 端口 `4455`；三个视频分别是 T 恤、毛衣、衬衫；根据留言切换对应视频并介绍商品；最后把主播回复作为文字写入 OBS。

## 当前项目基线

- 实现目录：`/Users/qiqi/my_code/ai-live-host`
- 运行时：Python 3.9.6，只用标准库。原方案中提到的 `obs-websocket-py`、`fastapi`、`uvicorn` 并未安装，也不是当前实现的依赖。
- OBS WebSocket：`127.0.0.1:4455`。密码从 `OBS_PASSWORD` 或 OBS 配置读取，不写入代码、文档或日志。
- OBS 场景：`场景`
- OBS 媒体源与商品映射：

| 商品 | product key | OBS 媒体源 | 本地视频文件 |
|---|---|---|---|
| T 恤 | `tshirt` | `媒体` | `~/Downloads/T恤.mp4` |
| 毛衣 | `sweater` | `媒体 2` | `~/Downloads/毛衣.mp4` |
| 衬衫 | `shirt` | `媒体 3` | `~/Downloads/衬衫.mp4` |

- 三个媒体源位于同一场景，必须互斥显示：显示目标源，隐藏另外两个源。
- 字幕源：`主播回复`，控制器会探测 OBS 可用文字插件并创建或复用该源。
- OBS WebSocket 配置路径：`~/Library/Application Support/obs-studio/plugin_config/obs-websocket/config.json`。只按需读取 `server_port` / `server_password`，不要把密码输出到终端记录或提交到仓库。
- 虚拟摄像机：OBS 输出 Program 给系统虚拟摄像头，抖音直播伴侣采集 OBS Virtual Camera；OBS 和直播伴侣需在同一台机器。

## Python 模块

完整的类、函数、常量、OBS 请求、边界行为与已知缺陷见 [references/python-modules.md](references/python-modules.md)。

| 文件 | 职责 |
|---|---|
| `host_brain.py` | 纯逻辑：识别商品和意图，生成主播回复 |
| `obs_ws.py` | 零依赖 WebSocket RFC 6455 + OBS WebSocket v5 客户端 |
| `obs_controller.py` | OBS 控制层：媒体源映射、互斥显示、重启播放、文字源维护 |
| `live_host.py` | 编排与 CLI：读取留言、生成回复、切视频、写字幕 |
| `tests/test_host_brain.py` | 商品、意图与回复逻辑测试 |
| `tests/test_obs_controller.py` | 媒体映射、可见性规划与文字源类型选择测试 |

## 标准流程

### 1. 检查 OBS 和配置

```bash
lsof -nP -iTCP:4455 -sTCP:LISTEN
```

确认 OBS 在运行且 4455 正在监听。查看 WebSocket 是否启用以及端口时，不要打印密码：

```bash
python3 -c 'import json,pathlib; p=pathlib.Path.home()/"Library/Application Support/obs-studio/plugin_config/obs-websocket/config.json"; c=json.loads(p.read_text()); print("port=", c.get("server_port"), "auth=", c.get("auth_required"))'
```

本地已确认的场景和源映射可能随用户修改而变化。真实运行前先连接一次，观察 `live_host.py` 打印的 `场景=...` 和 `媒体源映射: ...`，不要盲信文档里的旧映射。

### 2. 先做离线验证

```bash
cd /Users/qiqi/my_code/ai-live-host
python3 -m unittest discover -s tests -v
python3 live_host.py --dry-run --comment "想看毛衣，多少钱"
```

预期共有 16 项单元测试通过；`--dry-run` 不连接 OBS，只打印 `[商品名] 意图=...` 和主播台词。

### 3. 启动真实控制

从 OBS 配置读取密码到环境变量（不回显密码），再执行：

```bash
cd /Users/qiqi/my_code/ai-live-host
export OBS_PASSWORD="$(python3 -c 'import json,pathlib; p=pathlib.Path.home()/"Library/Application Support/obs-studio/plugin_config/obs-websocket/config.json"; print(json.loads(p.read_text()).get("server_password", ""))')"

python3 live_host.py --comment "想看毛衣，多少钱"
python3 live_host.py --comments-file comments.txt
python3 live_host.py --comments-file comments.txt --tail
printf '%s\n' '第三件衬衫怎么选码' | python3 live_host.py
```

常用参数与环境变量：

- `--host` / `OBS_HOST`：默认 `127.0.0.1`
- `--port` / `OBS_PORT`：默认 `4455`
- `--password` / `OBS_PASSWORD`：OBS WebSocket 密码
- `--scene` / `OBS_SCENE`：不传时使用 `GetCurrentProgramScene` 获取当前节目场景
- `--reply-source`：默认 `主播回复`
- `--comment`：处理单条留言
- `--comments-file`：从文件按行读取留言
- `--tail`：配合 `--comments-file` 持续读取新增行
- `--interval`：tail 轮询间隔，默认 `0.5` 秒
- `--dry-run`：只做决策，不连接 OBS

### 4. 验证结果

- OBS 当前场景只启用目标商品对应的媒体源，另外两个媒体源处于禁用状态。
- 切换到不同商品时，目标媒体源会触发 `OBS_WEBSOCKET_MEDIA_INPUT_ACTION_RESTART` 从头播放；同一商品连续留言不会重启视频，只更新字幕。
- OBS 文字源 `主播回复` 的内容与 `format_decision()` 打印的主播台词一致。
- 回复商品识别优先级：留言中明确提到的商品 -> 上一条正在展示的商品 -> 默认 `tshirt`。

## 行为规则

- `detect_product()` 先做 NFKC、转小写、去空白和连接符，再按别名首次出现位置匹配；没有别名时按“第一/第二/第三件”“媒体1/2/3”等序数匹配。
- `product_from_source()` 可直接识别去除空白后的 `媒体` / `媒体1` / `媒体2` / `媒体3`，也会从源名和文件名中的商品关键词推断。
- `detect_intent()` 按固定顺序匹配：`price`、`size`、`color`、`material`、`shipping`、`stock`，都不命中时返回 `intro`。
- `respond()` 对空留言仍会返回默认 T 恤介绍，不抛异常；批量处理入口 `handle_many()` 会跳过空行。
- 价格、库存、颜色、面料、发货等回复都是安全模板，提示以直播间商品列表/商品详情页为准，不编造具体价格或库存。
- `ObsController` 在场景没有 `主播回复` 时会自动创建文字源；没有可用文字插件时抛错。
- 连接 OBS 失败时 CLI 返回码为 `1` 并输出中文错误；运行中途的 OBS 错误会向上抛出，并在 `finally` 中关闭连接。

## 已知缺陷与边界

- `live_host.py` 的交互式 TTY 分支只打印了提示，没有给 `comments` 赋值；直接在终端无参数运行会触发 `UnboundLocalError`。使用 `--comment`、`--comments-file`、管道 stdin，或在代码中把该分支补成 `comments = iter_stdin()`。
- 尺码意图关键词包含单字 `码`，匹配较宽泛；已针对“穿什么码”回归测试。
- `obs_ws.py` 只实现串行请求-响应，忽略 OBS 事件（`eventSubscriptions=0`），默认超时 5 秒，单帧/消息上限 4 MiB；不适合高并发事件驱动。
- OBS 原生媒体源不支持精确 seek；当前只做可见性切换和重启播放。
- 如果源名、文件名或场景名被改动，自动映射可能失效或找不到源。此时检查连接日志打印的 `media_map`，修正 OBS 名称或对应常量。

## 排错

| 现象 | 原因 | 处理 |
|---|---|---|
| `Operation not permitted` 或连接超时 | 沙箱禁止访问本机端口，或 OBS 未启动/未监听 4455 | 先 `lsof` 检查；真实连接改在允许本机网络的环境中执行 |
| `OBS WebSocket 需要密码` / `认证失败，请检查 OBS_PASSWORD` | 密码缺失或与 OBS 配置不一致 | 从 OBS 配置读取 `server_password`，仅通过环境变量或参数传入 |
| `未找到商品 ... 对应的媒体源` | 场景内源名/文件名不匹配，或 `media_map` 为空 | 连接后查看 `媒体源映射`；确认源名与文件含 T恤/毛衣/衬衫或媒体序号 |
| `媒体源 ... 不在当前场景中` | 场景切换或映射缓存过期 | 重新连接触发 `refresh()`，确认 `--scene` 与 OBS 当前场景一致 |
| `OBS 没有可用的文字来源插件` | 缺少文字插件 | 检查 OBS 是否有 `text_ft2_source` 或 `text_gdiplus` 类输入 |
| 三个视频同时可见 | 没有经过 `switch_media()`，或手动修改过场景 | 调用控制链路切入目标商品，控制器会禁用其他映射源 |
| 画面不更新 | 虚拟摄像机未启动、输出不是 Program、直播伴侣未选 OBS Virtual Camera | 检查 OBS 虚拟摄像机、Program 输出以及直播伴侣摄像头设备 |
| `UnboundLocalError: comments` | 交互式 TTY 入口缺陷 | 用文件/stdin/`--comment` 输入，或修复 `live_host.py` 的 else 分支 |

## 来源与参考

- 需求记录：`/Users/qiqi/my_code/run.md`
- 环境操作记录：`/Users/qiqi/my_git/claude-code-gateway-setup/env_set.md`
- OBS 虚拟摄像机方案参考：`/Users/qiqi/my_git/short-drama-architecture/obs2zb.md`
- Python 实现：`/Users/qiqi/my_code/ai-live-host`
- 详细模块说明：[references/python-modules.md](references/python-modules.md)
