# ai-live-host Python 模块详解

本文记录 `/Users/qiqi/my_code/ai-live-host` 的实际实现。项目共 4 个主模块、2 个测试文件，无第三方依赖，使用 Python 3.9+ 标准库。

## 总体数据流

```text
live_host.main()
  -> 读取 --comment / --comments-file / stdin
  -> LiveHost.handle(comment)
       -> host_brain.respond(comment, current_product)
             -> detect_product()
             -> detect_intent()
             -> generate_reply()
             -> HostReply(product, product_name, intent, text)
       -> ObsController.switch_media(reply.product, restart=changed)
             -> plan_visibility(media_map, product)
             -> SetSceneItemEnabled(隐藏其他源 / 显示目标源)
             -> TriggerMediaInputAction(RESTART)  // 仅商品变化时
       -> ObsController.set_reply_text(reply.text)
             -> ensure_reply_source()
             -> SetInputSettings(text=reply.text, overlay=True)
  -> format_decision(reply) 打印结果
```

`--dry-run` 时 `controller=None`，只执行 `host_brain` 逻辑和 `current_product` 状态更新，不访问 OBS。

## 1. `host_brain.py`：商品、意图与话术

文件共 273 行，纯逻辑模块，只依赖 `re`、`unicodedata`、`dataclasses`、`typing`。

### 常量与数据结构

- `PRODUCT_ORDER = ("tshirt", "sweater", "shirt")`：默认商品顺序和兜底商品。
- `PRODUCTS`：三类商品的配置字典，每项包含：
  - `name`：中文商品名，`T恤` / `毛衣` / `衬衫`。
  - `aliases`：商品别名，例如 `t恤`、`短袖`、`针织衫`、`羊毛衫`、`衬衣`。
  - `intros`：两条中文介绍话术，用于 `intro` 意图和未知意图兜底。
- `INTENT_PATTERNS`：有序的意图关键词表：
  1. `price`：多少钱、什么价、价格、便宜、优惠、折扣、活动、到手价、几块、券
  2. `size`：尺码、码数、什么码、选码、码、大小、身高、体重、显胖、显瘦、合适吗、合身、m码、l码、xl、xxl
  3. `color`：颜色、色号、常见颜色词
  4. `material`：面料、材质、成分、纯棉、羊毛、起球、掉色、缩水、怎么洗、洗护
  5. `shipping`：发货、快递、几天到、包邮、退货、退换、售后
  6. `stock`：有货、库存、现货、还有吗、能拍吗、补货、没货
- `ORDINAL_PATTERNS`：把“第一/第1/一件/1号”“媒体1/视频1”等映射到 `tshirt`，把“第二/媒体2”映射到 `sweater`，把“第三/媒体3”映射到 `shirt`。
- `HostReply`：冻结 dataclass，字段为 `product`、`product_name`、`intent`、`text`。

### 函数

#### `normalize_text(text: str) -> str`

- 使用 `unicodedata.normalize("NFKC", text or "").lower()` 统一全半角和大小写。
- 通过 `re.sub(r"[\s\-_·•]+", "", normalized)` 去掉空格、连字符、下划线和间隔点。
- 因此 `媒体 2`、`媒体-2`、`媒体_2` 都会归一为 `媒体2`。

#### `detect_product(text: str) -> Optional[str]`

1. 归一化留言；空字符串返回 `None`。
2. 遍历每个商品别名，记录 `(首次出现位置, -别名长度, product)`；排序后取第一项，即“出现更早优先，同位置更长别名优先”。
3. 如果没有别名命中，再按 `ORDINAL_PATTERNS` 的顺序做正则匹配，支持“第一件”“第二款”“媒体 3”等。
4. 都未命中返回 `None`。

#### `product_from_source(source_name: str, file_path: str = "") -> Optional[str]`

- 先把 `source_name` 归一化，直接匹配 `媒体`/`媒体1` -> `tshirt`，`媒体2` -> `sweater`，`媒体3` -> `shirt`。
- 若没有直接匹配，取 `file_path` 最后一个路径段，与 `source_name` 拼在一起交给 `detect_product()` 匹配商品关键词。
- OBS 中实际源名 `媒体 2` 会先归一为 `媒体2`，因此可直接映射到 `sweater`。

#### `detect_intent(text: str) -> str`

- 按 `INTENT_PATTERNS` 的固定顺序扫描，返回第一个命中的意图。
- 例如同时问“毛衣多少钱，什么材质”，由于 `price` 排在 `material` 前，会返回 `price`。
- 没有命中返回 `intro`。
- 已知宽匹配点：`size` 包含单字 `码`，会覆盖较广泛的含“码”留言；“穿什么码”已通过回归用例。

#### `_variant_index(comment: str, count: int) -> int`

- `count <= 1` 返回 `0`；否则返回 `sum(ord(char) for char in comment) % count`。
- 用于在两条 `intros` 中稳定地选择一条，同一留言每次得到相同介绍。

#### `generate_reply(product: str, intent: str, comment: str = "") -> str`

- `product` 不在 `PRODUCTS` 时抛 `ValueError("unknown product: ...")`。
- `intro` 或未知意图：按 `_variant_index()` 选一条商品介绍。
- 其他意图使用带 `{name}` 占位符的模板，调用 `.format(name=name)` 填充中文商品名。
- 模板不提供具体价格、库存、材质参数或发货承诺，统一提示以直播间商品列表/商品详情页为准。

#### `respond(comment: str, current_product: Optional[str] = None) -> HostReply`

1. `normalized = (comment or "").strip()`。
2. 商品选择顺序：`detect_product(normalized)` -> `current_product` -> `PRODUCT_ORDER[0]`（`tshirt`）。
3. 如果传入的 `current_product` 非法，也会回退到 `tshirt`。
4. 计算意图与回复文本，返回 `HostReply`。

## 2. `obs_ws.py`：零依赖 OBS WebSocket v5 客户端

文件共 354 行，只使用 `socket`、`struct`、`hashlib`、`base64`、`json`、`uuid`、`os` 等标准库。

### 异常体系

- `ObsError(RuntimeError)`：所有 OBS 控制错误的基类。
- `ObsConnectionError(ObsError)`：连接失败、超时、断开、认证失败。
- `ObsProtocolError(ObsError)`：握手/帧格式/消息过大/UTF-8 解码错误。
- `ObsRequestError(ObsError)`：OBS 返回 `requestStatus.result=false`，保存 `request_type`、`code`、`comment`，错误文本包含请求名和错误码。

### WebSocket 协议层

- `WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"`。
- `build_authentication(password, salt, challenge)` 实现 OBS WebSocket v5 认证：
  1. `secret = base64(sha256(password + salt))`
  2. `auth = base64(sha256(secret + challenge))`
- `_WebSocketConnection` 负责单条 WebSocket 连接：
  - `connect()`：TCP 连接后发送 HTTP Upgrade 请求，生成随机 `Sec-WebSocket-Key`，校验状态码 `101` 以及 `Sec-WebSocket-Accept == base64(sha1(key + WS_GUID))`；IPv6 主机头会加方括号。
  - `send_text()`：以 UTF-8 文本帧发送。
  - `recv_text()`：处理分片帧、Ping/Pong（自动回 Pong）、Close 帧；总消息超过 4 MiB 抛协议错误；关闭码 `4009` 转换为“认证失败，请检查 OBS_PASSWORD”。
  - `_send_frame()`：客户端帧强制加 4 字节随机掩码，支持 7/16/64 位长度字段。
  - `_recv_frame()`：拒绝 RSV 扩展位；支持服务端未掩码帧，也兼容带掩码帧；单帧上限 4 MiB。
  - `close()`：尽力发送关闭码 `1000`，再 shutdown/close socket，保持幂等。
  - 内部维护 `_buffer`，`_recv_exact()` 和 `_recv_until()` 支持跨 TCP 包读取。

### OBS WebSocket v5 协议层

`ObsWebSocketClient(host="127.0.0.1", port=4455, password=None, timeout=5.0)`：

- `connected` 属性：检查 `_ws` 存在且未关闭。
- `connect()`：
  - 已连接时直接返回。
  - 建立 WebSocket 后读取 OBS `Hello`（op `0`），提取 `rpcVersion`。
  - 发送 `Identify`（op `1`）：`rpcVersion` 取 Hello 中的值，`eventSubscriptions=0`；若 Hello 带 `authentication`，必须提供密码并加入 `build_authentication()` 结果。
  - 循环读取消息，遇到 `Identified`（op `2`）完成握手；遇到事件（op `5`）跳过；其他 opcode 报错。
- `call(request_type, request_data=None)`：
  - 未连接时自动调用 `connect()`。
  - 生成 UUID 作为 `requestId`，发送 op `6` Request，载荷包含 `requestType`、`requestId`、`requestData`。
  - 只接受匹配该 `requestId` 的 op `7` RequestResponse；跳过事件 op `5` 和其他不匹配响应。
  - 若 `requestStatus.result` 为假，抛 `ObsRequestError(request_type, code, comment)`。
  - 成功返回 `responseData`，没有则返回 `{}`。
  - 传输层异常时关闭连接并转换为 `ObsConnectionError`。
- `close()`：关闭并清空底层连接。

协议特点：串行请求-响应，不处理 OBS 推送事件，不并发复用同一客户端调用；默认 5 秒超时，单帧/消息上限 4 MiB。

## 3. `obs_controller.py`：OBS 场景与媒体源控制

文件共 190 行，依赖 `host_brain` 与 `obs_ws`。

### 常量与纯函数

- `DEFAULT_MEDIA_SOURCES`：
  ```python
  {
      "tshirt": ("媒体", "媒体1"),
      "sweater": ("媒体2",),
      "shirt": ("媒体3",),
  }
  ```
  用于无法从文件名/源名推断时的兜底。
- `TEXT_KIND_HINTS = ("text_ft2_source", "text_gdiplus", "text_ft2", "text")`：文字输入插件探测优先级。
- `DEFAULT_REPLY_SOURCE = "主播回复"`。
- `resolve_media_map(entries)`：
  - `entries` 每项可以是三元组 `(product, source_name, local_file)` 或二元组 `(source_name, local_file)`。
  - 没给 `product` 时调用 `product_from_source(source_name, local_file)`。
  - 每个商品只保留第一条匹配，返回 `product -> source_name`。
- `plan_visibility(media_map, product)`：
  - 返回 `(show, hide)`。
  - `show` 是 `media_map.get(product)`；`hide` 是映射中除该商品外的所有源，保持原字典顺序。
- `pick_text_kind(available_kinds)`：
  - 按 `TEXT_KIND_HINTS` 顺序，在 `available_kinds` 中找第一个“包含提示字符串”的类型。
  - 例如优先 `text_ft2_source_v2`，再考虑 `text_gdiplus_v2`，最后泛化匹配含 `text` 的插件；无匹配返回 `None`。

### `ObsController`

构造参数：`host="127.0.0.1"`、`port=4455`、`password=None`、`scene=None`、`reply_source="主播回复"`、`timeout=5.0`。

内部状态：

- `client: ObsWebSocketClient`
- `scene`：显式传入或连接后获取
- `reply_source`：默认 `主播回复`
- `_media_map`：`product -> source_name`
- `_scene_items`：`source_name -> sceneItemId`
- `_text_kind`：探测到的文字输入类型缓存

关键方法：

#### `connect()` / `refresh()`

- `connect()`：连接 WebSocket 后立即 `refresh()`。
- `refresh()`：
  1. 检查客户端已连接。
  2. 如果 `scene` 未设置，调用 `GetCurrentProgramScene` 取 `sceneName`。
  3. 调用 `GetSceneItemList`（参数 `sceneName`），建立 `sourceName -> sceneItemId` 映射，保留原始 `sceneItems` 数据。
  4. 调用 `_detect_media_map(items)` 探测媒体映射。
  5. 若仍为空，用 `DEFAULT_MEDIA_SOURCES` 中存在于当前场景的源名兜底。

#### `_detect_media_map(items)`

- 对每个场景项调用 `GetInputSettings(inputName=sourceName)`，读取 `inputSettings.local_file` 或 `inputSettings.file`。
- 非输入类场景项调用失败时捕获 `ObsError` 并将路径置空，不中断整体探测。
- 汇总 `(None, source_name, local_file)` 交给 `resolve_media_map()`。
- 仍无映射时，按 `DEFAULT_MEDIA_SOURCES` 的顺序和源名匹配生成兜底映射。
- 代码中 `if name in self._scene_items and item.get("inputKind") in (None, ""): pass` 是无效空分支，不影响行为。

#### `switch_media(product, restart=True) -> dict`

1. 校验 `product` 属于 `PRODUCTS`，否则抛 `ValueError`。
2. 用 `plan_visibility()` 算目标和需要隐藏的源。
3. 没有目标源或目标源不在 `_scene_items` 时抛 `ObsError`。
4. 对 `hide` 中的每个源调用 `SetSceneItemEnabled(..., sceneItemEnabled=False)`；不在当前场景映射中的跳过。
5. 对目标源调用 `SetSceneItemEnabled(..., sceneItemEnabled=True)`。
6. 如果 `restart=True`，调用 `TriggerMediaInputAction`：
   - `inputName = 目标源`
   - `mediaAction = "OBS_WEBSOCKET_MEDIA_INPUT_ACTION_RESTART"`
7. 返回 `{"product": product, "source": show, "hidden": list(hide)}`。

#### `ensure_reply_source() -> str`

1. `_text_kind` 未缓存时调用 `GetInputKindList`，用 `pick_text_kind()` 选文字插件；找不到抛 `ObsError`。
2. 如果 `reply_source` 已在 `_scene_items` 中，直接返回。
3. 否则调用 `CreateInput`：
   - `sceneName = self.scene`
   - `inputName = self.reply_source`
   - `inputKind = self._text_kind`
   - `inputSettings = {"text": ""}`
   - `sceneItemEnabled = True`
4. 创建后调用 `refresh()` 更新场景项缓存并返回源名。

#### `set_reply_text(text: str)`

- 先 `ensure_reply_source()`。
- 调用 `SetInputSettings`，参数为 `inputName=reply_source`、`inputSettings={"text": text}`、`overlay=True`。
- 只写 `text` 字段，样式、字体、位置依赖 OBS 插件默认值或用户手动配置。

#### `hide_reply_text()`

- 如果 `reply_source` 在 `_scene_items` 中，调用 `SetSceneItemEnabled(..., False)`；否则静默返回。
- 当前 `LiveHost` 不会调用该方法，属于预留控制能力。

#### `media_map()` / `close()`

- `media_map()` 返回内部映射的浅拷贝，避免调用方直接改内部状态。
- `close()` 关闭底层 WebSocket。

## 4. `live_host.py`：编排入口与 CLI

文件共 121 行，依赖 `host_brain`、`obs_controller`、`obs_ws`。

### 命令行参数

| 参数 | 默认值 | 说明 |
|---|---|---|
| `--host` | `OBS_HOST` 或 `127.0.0.1` | OBS WebSocket 主机 |
| `--port` | `OBS_PORT` 或 `4455` | OBS WebSocket 端口 |
| `--password` | `OBS_PASSWORD` | OBS WebSocket 密码 |
| `--scene` | `OBS_SCENE` 或 `None` | 不传时自动获取当前节目场景 |
| `--reply-source` | `主播回复` | 字幕来源名 |
| `--comment` | 无 | 处理单条留言后退出 |
| `--comments-file` | 无 | 从文本文件逐行读取留言 |
| `--tail` | `False` | 与 `--comments-file` 配合持续读新增行 |
| `--interval` | `0.5` | tail 轮询间隔，最小实际 sleep 为 0.05 秒 |
| `--dry-run` | `False` | 不连接 OBS，只打印决策结果 |

### `LiveHost`

- `__init__(controller, reply_source)`：
  - `controller` 可为 `None`（dry-run）。
  - `current_product` 初始为 `None`。
  - 保存 `reply_source`，但实际切换/写字幕使用传入的 `controller` 配置。
- `handle(comment) -> HostReply`：
  1. 调 `host_brain.respond(comment, current_product)`。
  2. `changed = reply.product != self.current_product`。
  3. 如果 `controller` 非空：先 `switch_media(reply.product, restart=changed)`，再 `set_reply_text(reply.text)`。
  4. 更新 `current_product = reply.product`。
  5. 返回 `HostReply`。
- 行为要点：同一商品连续留言时不重启视频（`restart=False`），但仍会更新字幕；第一次处理时 `current_product=None`，因此一定重启目标视频。
- `handle_many(comments)`：逐条去空白，跳过空行，对每条有效留言调用 `handle()` 并 yield 结果。

### 输入读取与输出

- `format_decision(reply)`：输出两行：
  ```text
  [毛衣] 意图=price
    主播台词：...
  ```
- `iter_stdin()`：逐行读取 `sys.stdin`。
- `iter_file_comments(path, tail, interval)`：
  - 先顺序 yield 文件已有内容。
  - `tail=False` 读完退出。
  - `tail=True` 后持续 `readline()`，读到行就 yield，读不到就 `time.sleep(max(0.05, interval))`。
- `main(argv)`：
  1. 解析 CLI 参数。
  2. 非 dry-run 时创建 `ObsController` 并 `connect()`；连接失败捕获 `ObsError`，向 stderr 输出错误并返回 `1`。
  3. 打印 `已连接 OBS host:port，场景=...` 和 `媒体源映射: ...`。
  4. 输入源优先级：`--comment` > `--comments-file` > 非 TTY 的 stdin > 交互式提示。
  5. 循环处理留言，捕获 `KeyboardInterrupt` 后打印停止提示，`finally` 关闭 OBS 连接。
  6. 正常结束返回 `0`。

### 已知入口缺陷

在 `main()` 的 `else` 分支（终端没有重定向、也没有传 `--comment` / `--comments-file`）中，只执行了：

```python
print("请输入客户留言（每行一条，Ctrl-D 结束）：")
```

没有给 `comments` 赋值，随后 `for reply in host.handle_many(comments)` 会触发 `UnboundLocalError`。规避方式是使用 `--comment`、`--comments-file` 或管道输入；如需修复，应在该分支补上 `comments = iter_stdin()`。

另外，`main()` 只捕获连接阶段和 `KeyboardInterrupt`；`handle()` 执行期间的 `ObsError` 不会被转成友好退出码，而是向上抛出，但连接仍会在 `finally` 中关闭。

## 5. 测试覆盖

项目使用 `unittest`，共 16 项测试，运行：

```bash
cd /Users/qiqi/my_code/ai-live-host
python3 -m unittest discover -s tests -v
```

### `tests/test_host_brain.py`（9 项）

- 商品别名识别：毛衣、衬衫、T 恤。
- 序数识别：第一件、第二款、第三件。
- 媒体编号识别：媒体1、媒体2、媒体 3。
- 无商品词返回 `None`。
- 六种意图识别及默认 `intro`。
- 回复包含目标商品名；未指定商品时沿用 `current_product`；空留言默认 `tshirt`。

### `tests/test_obs_controller.py`（7 项）

- 通过本地文件路径识别媒体映射。
- 通过源名识别媒体映射。
- `plan_visibility()` 正确返回显示源和隐藏列表。
- 文字插件优先级：freetype、gdiplus、无匹配返回 `None`。

### 未覆盖范围

- `obs_ws.py` 的真实 WebSocket 握手、认证、帧分片与错误处理。
- `live_host.py` 的 CLI 输入分支、tail 循环和真实 OBS 联调。
- `ObsController` 具体 OBS 请求的 mock 行为（目前测试只覆盖纯函数）。

## 6. OBS WebSocket 请求总表

| 请求 | 调用位置 | 关键参数 | 返回值/用途 |
|---|---|---|---|
| `GetCurrentProgramScene` | `ObsController.refresh` | 无 | `sceneName`，确定当前场景 |
| `GetSceneItemList` | `ObsController.refresh` | `sceneName` | `sceneItems`，获取 `sourceName` 与 `sceneItemId` |
| `GetInputSettings` | `ObsController._detect_media_map` | `inputName` | `inputSettings.local_file` / `file`，用于识别商品 |
| `SetSceneItemEnabled` | `switch_media` / `hide_reply_text` | `sceneName`, `sceneItemId`, `sceneItemEnabled` | 控制媒体源或字幕源可见性 |
| `TriggerMediaInputAction` | `switch_media` | `inputName`, `mediaAction=OBS_WEBSOCKET_MEDIA_INPUT_ACTION_RESTART` | 商品变化时重启目标视频 |
| `GetInputKindList` | `ensure_reply_source` | 无 | `inputKinds`，探测可用文字插件 |
| `CreateInput` | `ensure_reply_source` | `sceneName`, `inputName`, `inputKind`, `inputSettings`, `sceneItemEnabled` | 创建字幕源 |
| `SetInputSettings` | `set_reply_text` | `inputName`, `inputSettings={"text": ...}`, `overlay=True` | 更新字幕内容 |

## 7. 扩展与修改指引

- 增加商品：在 `host_brain.PRODUCTS` 增加 `name` / `aliases` / `intros`，在 `PRODUCT_ORDER`、`DEFAULT_MEDIA_SOURCES` 和 OBS 源名映射中同步增加。
- 增加意图：在 `INTENT_PATTERNS` 增加关键词组，并在 `generate_reply()` 的 `replies` 模板中补文案。
- 修改回复风格：只改 `generate_reply()` 的安全模板；不要在代码中编造价格、库存或具体面料成分。
- 改变匹配规则：`normalize_text()` 会影响商品、意图和 OBS 源名识别，改前同时跑 `host_brain` 和 `obs_controller` 测试。
- 支持 OBS 事件：当前客户端 `eventSubscriptions=0` 且 `call()` 会跳过 op `5`，需要新增事件回调与并发读取模型，不能直接复用现有串行循环。
- 相关辅助脚本：`tools/extract_frame.swift` 使用 AVFoundation/AppKit 从视频抽取一帧，取视频 0.2–2 秒之间的中点，最大 720×1280，输出 JPEG；不属于 Python 控制链路。
