# Sol/Terra Responses API 能力探测

## 范围与安全约束

- 探测日期：2026-07-19。
- Base URL：使用 Desktop Codex 与 VS Code Codex 各自权威连接配置中的同一服务地址。
- Sol Key 与 Terra Key 始终从各自 profile 读取并独立使用。
- 本文不记录 API Key、响应正文、Response ID 或完整错误信息。
- 请求仅用于验证糖包首版依赖的协议能力。

## 结果

| 模型 | 流式 Responses | `medium` | `high` | `xhigh` | 图片输入 | 原生 `web_search` |
|---|---|---|---|---|---|---|
| `gpt-5.6-sol` | 通过 | 通过 | 通过 | 通过 | 通过 | 通过 |
| `gpt-5.6-terra` | 通过 | 通过 | 通过 | 通过 | 通过 | 通过 |

## 流式事件

两个模型的最小文本请求均返回 HTTP 200，并观察到以下 Responses SSE 事件：

- `response.created`
- `response.in_progress`
- `response.output_item.added`
- `response.content_part.added`
- `response.output_text.delta`
- `response.output_text.done`
- `response.content_part.done`
- `response.output_item.done`
- `response.completed`

服务没有额外发送传统 `[DONE]` 标记，因此客户端必须以 `response.completed` 作为主要完成信号，不能只等待 `[DONE]`。

## 联网搜索

- 两个模型在 `reasoning.effort = xhigh`、`tools = [{ type: "web_search" }]`、`tool_choice = "required"` 下均返回 HTTP 200。
- 两者的 output item 均包含 `web_search_call` 与 `message`。
- 最小强制搜索探测的总 token 使用量约为 Sol 4,792、Terra 4,573；这是 `xhigh + required search` 的压力探测，不代表自动搜索的日常成本，但足以说明“最高”档应在 UI 中标注更慢、更耗额度。
- 该最小日期回答没有生成 URL citation annotation；实现时仍需按 Responses 规范解析 `web_search_call.action.sources` 和文本 annotations，并使用更适合引用的集成测试验证展示。

## 图片输入

- 最初使用 1×1 Data URL PNG 时两个模型均返回 HTTP 400 `invalid_request_error / invalid_value`。
- 改用程序生成的标准 32×32 PNG、`detail = low` 后，两者均返回 HTTP 200。
- 结论：两个模型支持 Responses `input_image` Data URL；客户端必须生成规范图片数据，不能假设任意极小或异常图片都会被服务接受。

## 实施影响

1. 协议层只需实现 `/responses`，无需 Chat Completions 回退。
2. SSE 完成条件以 `response.completed` 为主，同时兼容连接正常结束与可选 `[DONE]`。
3. 图片发送前必须完成解码校验、尺寸规范化、格式转换和体积控制。
4. `web_search` 可默认随每次请求声明，并设置 `tool_choice = "auto"`；只有测试或明确“必须搜索”的产品行为才使用 `required`。
5. 思考强度可安全提供 `medium`、`high`、`xhigh` 三档；“最高”应提示额外延迟与额度消耗。
6. 搜索活动与来源展示必须同时解析 tool call item、sources 和 URL citation annotations，不能只解析回答正文。

## 后台模式兼容性

- 两个模型均接受 `background = true` 与 `stream = true`，返回 HTTP 200、Response ID 和连续 `sequence_number`。
- 流完成后，按官方接口调用 `GET /responses/{response_id}`，两个模型对应请求均返回 HTTP 404。
- 结论：当前兼容服务只接受后台字段或返回后台形态事件，但没有实现 Responses retrieve/polling 存储接口，无法支持可靠的断线恢复。
- 糖包首版不得启用后台模式；所有档位使用普通流式请求。应用进程仍存活时可继续接收，连接或进程中断后标记失败并允许重试。
- 如果服务未来支持 retrieve/cancel/resume，再通过能力探测与 feature flag 启用，不修改首版用户界面。
