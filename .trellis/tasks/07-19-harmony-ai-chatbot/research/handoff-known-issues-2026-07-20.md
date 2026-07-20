# 糖包未完成问题交接（2026-07-20）

## 当前结论

当前代码可以编译，领域/基础设施契约测试可运行，但还不能作为可用版本发布。
最大阻塞是 nova 14 上的真实 Responses 请求不稳定；图片链路虽然已补上多处修复，
仍缺一轮干净的真实相册照片验收。后续应优先使用模拟器和确定性网络替身完成 UI
回归，只在阶段性通过后打一次真机包。

## P0：纯文本发送后长期没有回复

### 真实证据

- nova 14 上新会话发送“你好”，安全日志记录到
  `TangbaoNetwork stage=request_start`，超过 70 秒仍没有 `http_status`。
- 同时在 Mac 上使用同一服务地址、模型、纯文本请求形状分别测试“带 web_search”与
  “不带 web_search”，两者均返回 HTTP 200，首包约 6–9 秒，总耗时约 8–10 秒。
- 因此这一次不是 ArkUI 已收到回答但未刷新；请求在手机 NetworkKit
  `requestInStream()` 的 HTTP 状态返回前就卡住了。也不能简单归因为密钥、模型 ID 或
  Responses 请求体必然无效。

### 下一步

1. 在 API 24 模拟器/真机增加脱敏阶段时间戳：`headersReceive`、首次 `dataReceive`、
   `dataEnd`、`requestInStream` resolve/reject；仍不得记录 URL、正文、响应、Data URL
   或凭据。
2. 用同一最小 body 对比 NetworkKit `request()` 与 `requestInStream()`；若前者稳定而
   后者卡住，收窄为流式 API/设备网络栈问题。
3. 分别验证 `webSearchEnabled=false` 与默认搜索请求，避免把工具调用延迟和传输卡死
   混在一起。
4. 不要把 connect timeout 继续无限增大。60 秒仍无响应头时应稳定进入可重试失败，
   页面必须结束“生成中”状态。

## P0：回答必须切换会话后才显示的风险仍未被真实 UI 测试覆盖

- 当前 `ChatOrchestrator` 的 snapshot/publish 契约测试通过，`ChatMessageDataSource`
  也为活动消息加入了 presentation revision key。
- 但现有测试没有驱动真实 ArkUI `LazyForEach + MarkdownMessage` 渲染树，不能证明
  text delta/completed 后当前会话一定立即重绘。
- 增加 test-only、确定性的 `ResponsesNetworkPort`：固定发出
  `textDelta("EMU_REPLY_1") -> completed`。用 `@ohos.UiTest` 断言不切换会话即可看到
  `EMU_REPLY_1`，并覆盖停止、失败、重试和重开会话。
- 给输入框、发送按钮、消息列表、回答文本、错误条和重试按钮增加稳定 inspector key，
  不要依赖坐标或泛化 accessibility 文案做回归。

## P0：相册图片链路尚未完成最终验收

### 已完成的代码修复

- 无 EXIF 的截图/普通图片不再因为 `getImageProperty(ORIENTATION)` 失败而被判坏图；
  Orientation 改为 best-effort，并解析 HarmonyOS 文档中的字符串取值。
- Data URL 编码改为按实际 `readSync` 返回长度循环读取，避免短读后的零字节进入 Base64。
- 归一化图片发送上限为 512 KiB；发送后附件投影到用户消息，重开会话可从持久化记录恢复。

### 未完成验证

- 需要用真实 PhotoViewPicker 选择：普通 JPEG、无 EXIF 截图、透明 PNG、大尺寸实拍图。
- 每张都必须验证发送前 `1 / 4` 与缩略图、发送后用户消息中的图片、HTTP 200、助手回答，
  以及重开会话后的图片持久化。
- 增加 rawfile native fixture：小 JPEG、透明 PNG、损坏文件，直接跑真实
  `HarmonyImageCodec + ImageNormalizer`，不能只用 fake codec/file I/O。
- 增加 2/3/4 图网格、四图发送/重开，以及 512 KiB 精确边界测试。

## P1：错误映射和恢复动作

- `ConnectionProbe` 仍只识别 `instanceof Error` 且只接受 number code；HarmonyOS
  plain-object/string-code `BusinessError`（例如 `"2300028"`）会被错误归类为 network。
- `2300052` 当前统一映射为“服务端未返回图片请求结果”；mapper 不知道请求是否含图片，
  纯文本若收到同码会出现错误引导。应把“是否含图”作为显式上下文，或使用中性文案。
- 继续保持失败消息的 `retryable` 语义：401/403/普通 400 不显示“重试”，只为真正可恢复
  的 timeout/network/rate-limit/interrupted 提供重试。

## 推荐回归顺序

1. `scripts/run-domain-contract-tests.mjs`，不打包，先跑快速契约测试。
2. 模拟器确定性 UI 测试：即时回复、错误状态、重试动作、消息重绘。
3. 模拟器/native 图片 fixture 测试。
4. Mac 真实服务最小 smoke，确认服务侧请求形状。
5. 最后才安装一次 nova 14 signed HAP，完成纯文本和真实相册图片验收。

## 发布边界

- 当前任务继续保持 `in_progress`，不要归档或打“已完成”标签。
- 本机签名文件、签名密码、设备 ID、HDC 日志、API Key 不进入 Git。
- 公开仓库必须继续使用 Asset Store 持久化两枚模型凭据；覆盖安装保留应用数据时无需重复输入。
