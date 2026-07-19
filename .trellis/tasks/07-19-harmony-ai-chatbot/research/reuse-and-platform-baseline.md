# 糖包：开源复用与 HarmonyOS 基线研究

## 结论

采用“全新精简 ArkTS 工程 + 成熟系统能力/OHPM 依赖 + 有选择地移植 MIT 实现”的路线。

不建议直接 fork 一个现成 AI 客户端作为产品基础。最接近需求的 Cube Chat 虽然功能成熟，但其主工程约有 258 个 ArkTS/TS 文件、100,634 行代码，包含多服务商、MCP、外部搜索、文档解析、同步、TTS、生图等大量糖包不需要的能力。完整继承会降低首版速度，并显著增加安全审计和长期维护成本。

## 推荐平台基线

- 目标真机：华为 nova 14，HarmonyOS 6.1.0.117 SP8，对应 HarmonyOS 6.1 / API 23 基线。
- 推荐编译工具：DevEco Studio 6.1.1 Release 与 HarmonyOS SDK API 24 Release。
- 推荐项目配置：以 API 24 编译/target，以 API 23 作为 compatibleSdkVersion，确保目标真机可安装，同时使用当前稳定工具链。
- 状态管理：使用 API 23 已稳定的 ArkUI V2 状态装饰器。
- 当前本机仅检测到 DevEco Studio 3.1.0.501、ohpm 1.2.0；该工具链过旧，无法作为 HarmonyOS 6.1/API 23–24 项目的可靠构建环境，实施前必须升级。

## 首选复用来源：Cube Chat

来源：<https://github.com/LongLiveY96/chatcube>

- 检查提交：`fd729d0f5c607763adc8ce054ad29171c66c78dc`
- 许可证：MIT
- 状态：仓库已归档；源码可依法复制、修改和分发，但必须保留 MIT 版权与许可文本。
- 基线：HarmonyOS 6.1 / API 23，ArkTS 原生。
- 已验证能力：OpenAI Responses、SSE 流式解析、`web_search`、搜索引用、图片附件、相册/相机、RDB 会话、Markdown、模型与思考强度。

### 可移植/借鉴的窄模块

1. `HttpService.ets`
   - 使用 `requestInStream`、`dataReceive`、`dataEnd` 实现 HarmonyOS 原生流式 HTTP。
   - 糖包应抽取最小 POST/SSE 生命周期、取消请求和错误映射，而不是复制全部通用网络封装。
2. `AIApiService.ets`
   - 参考 Responses 请求体、SSE 事件分帧、`output_text`、reasoning、`web_search_call` 与 URL citation 解析。
   - 原文件约 5,005 行并支持大量供应商；糖包只实现 Responses + Sol/Terra，不能整文件照搬。
3. `AttachmentPicker.ets`
   - 使用 `photoAccessHelper.PhotoViewPicker` 选择相册图片。
   - 使用 `cameraPicker.pick` 调起系统相机；该路线可避免应用直接持有相机权限。
4. `DatabaseService.ets`
   - 参考 `relationalStore` 的 sessions/messages/attachments 表关系、事务删除和最近更新时间排序。
   - 原文件约 3,806 行；糖包应重建最小 schema，不复制多服务商、助手、同步和导入导出表。
5. `ChatMarkdownHybridRenderer.ets`
   - 参考 Markdown 增量渲染、主题适配、链接点击和代码块交互。
6. 搜索来源模型与 UI
   - 参考 `SearchReference.ets`、Responses `web_search_call.action` 以及 URL citation annotation 的映射方式。

### 明确不复用的部分

- Cube Chat 将 provider API Key 存入 RDB 的 `api_key` 字段，并允许导入导出密钥；糖包不得复制这一方案。
- 不引入其多服务商 registry、MCP、外部搜索引擎、TTS、文档解析、生图、账号、同步、备份、桌面卡片或主题市场。
- 不复制 Cube Chat 品牌、图标、界面视觉和文案。
- 其自动化测试覆盖较少；移植代码必须由糖包自己的单元测试和真机测试兜底。

## 推荐 OHPM 依赖

### `@cangjie-tpc/markdown_hybrid` 1.3.6

- 许可证：Apache-2.0。
- Registry：OpenHarmony OHPM。
- 用途：HarmonyOS 原生 Markdown 渲染，可覆盖标题、列表、引用、表格、代码块和链接。
- 风险：包含仓颉/native interop 动态库，需要在 API 23/24 工程中实际编译、暗色主题和长流式文本压测。
- 结论：首选 Markdown 方案；若目标工具链或真机兼容失败，再降级为 ArkTS 自建基础 Markdown 分块渲染，不优先使用 WebView。

### `@lyb/media-preview` 1.3.x

- 许可证：Apache-2.0。
- 用途：图片缩放、滑动预览和转场。
- 状态：OHPM 最近仍有发布，依赖少。
- 结论：可用于 1–4 张图片的全屏预览；如果引入后包体或手势冲突明显，首版可用系统/ArkUI 简单预览替代。

## HarmonyOS 系统能力优先级

| 需求 | 推荐能力 | 说明 |
|---|---|---|
| 流式 Responses | `@kit.NetworkKit` HTTP `requestInStream` + `dataReceive` | 不引入 JS EventSource polyfill |
| 会话/消息 | `@kit.ArkData` `relationalStore` | 本地结构化存储与事务删除 |
| 普通设置 | `@kit.ArkData` `preferences` | 仅存 Base URL、默认模型、思考档位等非秘密数据 |
| 两枚 API Key | `@kit.AssetStoreKit` | 使用安全凭据存储；RDB 只保存 key alias/配置状态，不保存 Key 明文 |
| 相册 | `photoAccessHelper.PhotoViewPicker` | 系统选择器、最多 4 张，避免全相册权限 |
| 拍照 | `cameraPicker.pick` | 调用系统相机，避免自建相机页和直接相机权限 |
| 图片处理 | Image Kit / ImageSource + Packing | 限制长边、格式和体积后再转 data URL |
| 打开引用 | `@kit.AbilityKit` / system browser want | 仅允许 http/https URL |

## 其他候选评估

### AGenUI

- 来源：<https://github.com/AGenUI/AGenUI>
- Apache-2.0，维护活跃，支持 HarmonyOS。
- 定位是 A2UI/生成式界面渲染，包含 C++ 核心与 NAPI 桥接；糖包只需要固定聊天界面，引入它属于过度设计。
- 结论：不引入。

### OpenHarmony App YunMoAi

- 来源：<https://github.com/gracienewd/openharmony-App-YunmoAi>
- ArkTS AI 聊天项目，但最后主要更新停留在 2024，且仓库未声明可验证许可证。
- 结论：只参考公开截图/架构说明，不复制源码。

### OneAI

- 来源：<https://github.com/Marssssss/OneAI>
- Apache-2.0、跨平台 Rust Agent 框架，能力完整但远超单用户聊天应用需要。
- 结论：不引入 Rust/UniFFI 内核。

### HarmonyOS AI Skill

- 来源：<https://github.com/DengShiyingA/harmonyos-ai-skill>
- MIT，覆盖 HarmonyOS 6.1/API 23、6.1.1/API 24 的开发知识。
- 用途：作为实现阶段的辅助检查资料，不能替代华为官方 API 文档和真机验证，也不是应用运行时依赖。

## 许可证与归属要求

- 在仓库增加 `THIRD_PARTY_NOTICES.md`，记录 Cube Chat、Markdown Hybrid、Media Preview 及实际复制的其他来源。
- 对从 Cube Chat 实质复制或改写的文件，在文件头标明来源仓库、检查提交和 MIT 许可证。
- 保留各 OHPM 包自带 LICENSE/NOTICE，并在发布包合规清单中列出。
- 禁止从未声明许可证的项目复制代码或素材。

## 实施建议

1. 升级 DevEco Studio 与 HarmonyOS SDK，先创建可在 nova 14 安装的最小 API 23/24 工程。
2. 用系统 Kit 完成网络、RDB、Asset Store、图片选择和相机，不引入对应自研框架。
3. 从零实现仅覆盖 `/responses` 的小型协议层，并对照 Cube Chat 的 MIT 实现补齐 SSE 边界、搜索引用和 reasoning 事件。
4. 引入 Markdown Hybrid，真机验证流式增量渲染；Media Preview 作为可替换依赖。
5. 先做 Sol/Terra 双 Key 与纯文本流式闭环，再按图片、自动搜索、会话管理顺序扩展。
