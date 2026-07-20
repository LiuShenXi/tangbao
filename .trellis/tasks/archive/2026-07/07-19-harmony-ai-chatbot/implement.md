# 糖包实施计划

> 2026-07-20 handoff: 当前仍有真机纯文本请求卡在响应头前、真实 ArkUI 即时重绘未被
> UI 自动化覆盖、相册图片未完成全类型真机验收等阻塞项。继续开发前先读
> `research/handoff-known-issues-2026-07-20.md`；任务保持 `in_progress`，不得发布或归档。

## 1. Execution Rules

- 当前任务在用户审阅并执行 `task.py start` 前保持 `planning`，不得提前写应用代码。
- Codex 使用 inline 模式；进入 Phase 2 前加载 `trellis-before-dev`，完成后加载 `trellis-check`。
- 每个阶段都必须保持可构建；不得积累多个未验证层后一次性调试。
- API Key 不得出现在命令、终端输出、测试 fixture、日志、截图或提交中。
- 引入或移植任何第三方代码时，同一阶段完成许可证记录。
- 现有 Desktop Codex 与 VS Code Codex 连接配置保持独立，不修改、不复制、不互相覆盖。

## 2. Phase A — Toolchain and Project Bootstrap

### A1. Upgrade development environment

- [ ] 安装 DevEco Studio 6.1.1 Release。
- [ ] 安装 HarmonyOS SDK 6.1.1/API 24，并确认 API 23 compatibility support。
- [ ] 使用 DevEco 随附/推荐的 Node、ohpm、Hvigor 与 HDC，避免继续使用全局旧版 ohpm 1.2.0。
- [ ] 登录开发者账号并配置仅本机使用的调试签名材料；签名密码、证书私钥和 profile 不提交仓库。
- [ ] 记录实际 IDE、SDK、Hvigor、ohpm、Node 与 HDC 版本到开发日志。

Validation:

```powershell
ohpm --version
node --version
hdc version
```

Review gate:

- 工具链版本与 API 24 Release 匹配。
- `hdc list targets` 能识别 nova 14 或后续测试设备。

Rollback:

- 不卸载旧 DevEco；新旧版本并存直到首个 HAP 在真机成功安装。

### A2. Create the HarmonyOS project at repository root

- [ ] 创建 Stage 模型 phone application，名称 `Tangbao`，bundle name `com.monas.tangbao`。
- [ ] 生成 `AppScope/`、`entry/`、`build-profile.json5`、Hvigor 与 OHPM 文件。
- [ ] 配置 API 24 target/compile 与 API 23 compatible baseline。
- [ ] 只声明 `phone` device type。
- [ ] 设置应用显示名称“糖包”和初始启动页。
- [ ] 初始化 Git 仓库并检查 `.gitignore` 覆盖签名文件、构建产物、设备日志和本地配置。

Validation:

```powershell
ohpm install
.\hvigorw.bat clean
.\hvigorw.bat assembleHap
```

在 DevEco/Hvigor 版本确认后，将最终可靠的 build/test 命令写入项目 README 与 Trellis spec；若生成器使用不同 task 名，以 `hvigorw --task-list` 的实际输出为准。

Review gate:

- 空应用可构建、签名、安装并在 nova 14 启动。
- 没有签名秘密或本机绝对路径进入 Git diff。

## 3. Phase B — Dependencies, Notices, and Design Tokens

### B1. Add only approved dependencies

- [ ] 添加 `@cangjie-tpc/markdown_hybrid` 1.3.6。
- [ ] 评估并添加 `@lyb/media-preview` 1.3.x；如果 API 23/24 或手势测试失败，暂不引入并使用简单 ArkUI 预览。
- [ ] 创建 `THIRD_PARTY_NOTICES.md`，记录包名、版本、来源与许可证。
- [ ] 保存 Cube Chat MIT 来源与检查提交，仅在实际复制/改写代码后记录对应文件。

Validation:

```powershell
ohpm install
ohpm list
.\hvigorw.bat assembleHap
```

Review gate:

- 依赖锁文件可重现。
- 所有依赖许可证符合个人分发场景。
- 首屏不加载无关 native/文档解析资源。

### B2. Implement design tokens and theme shell

- [ ] 建立 light/dark palette、spacing、radius、typography 和 motion tokens。
- [ ] 完成根 Navigation、Onboarding/Chat/Settings 占位路由。
- [ ] 实现系统主题、系统字体缩放和减少动态效果读取。
- [ ] 实现“糖纸光带”静态/动态两种表现，但不接真实流式数据。

Validation:

- DevEco Preview/模拟器检查 light/dark。
- 真机检查大字体和 reduced motion。
- 截图确认没有复制豆包或 Cube Chat 视觉。

## 4. Phase C — Domain Contracts and Tests First

### C1. Define domain models

- [ ] 定义 ModelProfile、ReasoningEffort、ChatSession、ChatMessage、Attachment、SearchSource、TokenUsage、AppError。
- [ ] 定义 RequestState 与单一 reducer。
- [ ] 定义 repository/network/security/media ports。
- [ ] 实现最近 12 轮上下文选择、首条问题标题截取和 token 聚合纯函数。

### C2. Add unit tests

- [ ] 12 轮边界、失败消息排除、混合模型历史。
- [ ] 中文/emoji 标题截取不会切坏 surrogate/grapheme。
- [ ] Reasoning 映射只允许 medium/high/xhigh。
- [ ] reducer 的所有状态转移与重复完成/取消幂等。
- [ ] URL scheme validation。

Review gate:

- UI、RDB 和 NetworkKit 尚未参与纯领域测试。
- 所有 action/status 分支在一个 reducer/decoder 中穷举处理。

## 5. Phase D — Secure Configuration and Persistence

### D1. API Key vault

- [ ] 实现 Asset Store 适配器，aliases 为 Sol/Terra 两项。
- [ ] 提供 set/query/remove/has，不提供 list-all 或 UI 明文读取 API。
- [ ] 写安全测试，确认异常与日志不含秘密。
- [ ] RDB/Preferences schema 审查确保没有 `api_key` 字段。

### D2. Preferences

- [ ] 保存 Base URL、onboarding 状态、最后模型、各模型最后 effort、可编辑模型 ID/显示名。
- [ ] Base URL 正规化：trim、去除多余尾斜杠、验证 HTTPS；允许用户显式保存 HTTP 仅用于未来本地开发时再单独决策，首版默认阻止非 HTTPS。

### D3. relationalStore schema v1

- [ ] 创建 sessions/messages/attachments/search_sources/tool_activities 表与索引。
- [ ] 实现 repositories 和 row mapping。
- [ ] 实现 session delete transaction、clear-all、attachment cleanup queue。
- [ ] 实现 500–1000 ms assistant draft checkpoint。

Validation:

- repository round-trip tests
- rollback tests
- delete/cleanup tests
- 搜索整个仓库确认 API Key 仅出现在接口名、测试描述和安全 adapter，不出现在值/fixture：

```powershell
rg -n --hidden "api[_-]?key|Authorization|Bearer" .
```

Review gate:

- API Key 不在 RDB、Preferences 或日志。
- 清空聊天数据默认不删除已配置 Key；“重置应用配置”才删除 Key。

## 6. Phase E — Onboarding and Settings

### E1. First-run flow

- [ ] 预填 Base URL。
- [ ] Sol/Terra 分别输入 Key，输入控件使用密码模式。
- [ ] 分别执行最小连接测试；只显示模型名、状态与脱敏错误。
- [ ] 两项测试成功后完成 onboarding，默认进入 Terra + medium。
- [ ] 说明对话与图片会发送到该 AI 服务。

### E2. Settings

- [ ] 编辑 Base URL、两模型 ID/显示名、两枚 Key。
- [ ] 重新测试单个模型。
- [ ] 显示 Key configured/not configured，不回显完整值。
- [ ] 提供清空会话数据与重置全部配置，两者二次确认且行为不同。

Validation:

- onboarding interruption/resume
- wrong key, wrong base URL, timeout, one-key-only states
- screenshot/log audit for secret leakage

## 7. Phase F — Responses Text Streaming Vertical Slice

### F1. HTTP stream transport

- [ ] 使用 NetworkKit `requestInStream`、`dataReceive`、`dataEnd` 和 cancellation。
- [ ] 实现 UTF-8-safe byte buffer 和 SSE line decoder。
- [ ] 正确处理 CRLF/LF、多个事件、一条事件跨多个 chunk、空行、可选 `[DONE]`。

### F2. Typed Responses decoder

- [ ] 解析 lifecycle、text delta、completion、failure、usage。
- [ ] 完成信号以 `response.completed` 为主。
- [ ] 未知事件只记录脱敏 type，不抛到 UI。
- [ ] 根据实测 fixture 增加 Sol/Terra 回归测试。

### F3. Minimal chat flow

- [ ] 发送纯文本并创建本地 user/assistant records。
- [ ] 流式更新 ChatStore，按节流间隔 checkpoint。
- [ ] 完成后事务保存最终 text/status/usage。
- [ ] 支持停止、失败、重试、重新生成。
- [ ] 支持同一会话切换模型并选择对应 Key。

Real-service validation:

- Sol/Terra medium/high/xhigh
- 完成事件没有 `[DONE]`
- 401/403、429、timeout、断网、用户取消
- app background/foreground；被中断后状态可恢复为可重试

Review gate:

- 纯文本端到端闭环在真机可用后，才进入图片和搜索。
- `ResponsesClient` 不包含多供应商分支。

Rollback:

- 如果移植的 Cube Chat SSE 逻辑耦合过重，保留领域接口，替换为独立最小 decoder，不回退到完整 AIApiService。

## 8. Phase G — Chat UI, Markdown, and Session Management

### G1. Chat shell

- [x] 实现 header、drawer、new chat，以及顶部合并的 model/effort selector；正文不重复显示会话标题/时间。
- [x] 实现 Lazy message list、紧凑 composer、keyboard avoidance 和 scroll-to-bottom；仅在附件/错误存在时扩展输入区。
- [ ] 实现 4 个空白页快捷建议，只填充不发送。

### G2. Message rendering

- [ ] 集成 Markdown adapter，支持约定语法。
- [ ] 代码块复制、链接安全打开。
- [x] 流式时使用轻量原生文本并保持列表顶部锚定，完成后只做一次最终 Markdown 渲染；增量更新不触发重复滚底。
- [ ] 实现复制回答、回答详情和 token 元信息入口。

### G3. Session drawer

- [ ] 新建、重命名、删除、最近排序。
- [ ] 标题用首问前约 20 字生成。
- [ ] reopen 后加载完整本地历史。

Validation:

- 100+ messages scroll performance
- long Markdown/table/code/link
- large font and dark mode
- rename/delete during idle only; active stream actions有明确限制

## 9. Phase H — Images and Camera

### H1. System acquisition

- [ ] PhotoViewPicker 多选，剩余名额限制到总计 4 张。
- [ ] CameraPicker 拍照并允许继续追加。
- [ ] 取消 picker 不产生错误消息。

### H2. Normalization

- [ ] copy URI to sandbox temp
- [ ] decode/orientation validation
- [ ] longest edge ≤ 2048 px
- [ ] JPEG quality around 82; transparent images preserve PNG
- [ ] target output ≤ 512 KiB per image
- [ ] save normalized attachment and thumbnail metadata

### H3. Request integration

- [ ] only current-message attachments become `input_image`
- [ ] use `detail: auto`
- [ ] base64 only in request memory
- [ ] prevent fifth image and invalid image
- [ ] delete attachment files with sessions

Validation:

- portrait/landscape, screenshot, transparent PNG, large camera photo, corrupt file
- four images on both models
- image request retry without duplicating local files
- no base64 in logs/RDB

Rollback:

- If media-preview causes API 23 issues, replace only preview adapter; picker, normalization and request path remain unchanged.

## 10. Phase I — Automatic Web Search and Citations

### I1. Request tools

- [ ] Always declare `web_search`, `tool_choice: auto`, and source include field.
- [ ] Parse search started/query/open-page/find-page states for user-visible summaries.

### I2. Source normalization

- [ ] Parse `web_search_call.action.sources` and URL citation annotations.
- [ ] Deduplicate by normalized URL.
- [ ] Store source title/domain/ranges as typed records.
- [ ] Render inline citations or a compact expandable source list.

### I3. Capability fallback

- [ ] On tool-specific invalid request, retry once without web_search.
- [ ] Mark search unavailable for the model only in current app session.
- [ ] Tell user the answer was generated without networking.
- [ ] Never retry authentication, rate-limit or general invalid requests as “search unsupported”.

Validation:

- current-news prompt that returns citations
- ordinary prompt where model chooses not to search
- forced-search integration fixture for parser coverage
- malformed/unsafe URL rejection
- duplicate sources and missing annotation ranges

## 11. Phase J — Usage Statistics and Polish

### J1. Usage

- [ ] persist usage from completed responses
- [ ] aggregate by model
- [ ] show request count/input/output totals in Settings
- [ ] show per-answer details
- [ ] exclude failed requests when provider returns no final usage; document partial behavior

### J2. Visual finish

- [ ] finalize light/dark palettes and semantic tokens
- [ ] apply sugar-wrapper ribbon only to active assistant bubble
- [ ] reduced-motion static alternative
- [ ] empty/error/loading copy review from end-user perspective
- [ ] icon and launch screen consistent with “糖包” without copying another brand

### J3. Accessibility

- [ ] accessibility labels and roles for icon-only buttons
- [ ] tap targets and contrast
- [ ] system font scaling without clipped composer/header
- [ ] screen reader order for message, source list and actions

## 12. Phase K — Quality Gate and Device Release Candidate

### K1. Automated checks

- [ ] format/lint
- [ ] type/compile
- [ ] unit tests
- [ ] repository tests
- [ ] API fixture tests
- [ ] clean debug and release HAP builds

Expected commands, finalized against the generated project:

```powershell
ohpm install
.\hvigorw.bat clean
.\hvigorw.bat test
.\hvigorw.bat assembleHap
```

### K2. Security audit

- [ ] no secret in Git history/diff/logcat/hilog
- [ ] no API Key column or preference
- [ ] all external URLs validated
- [ ] error bodies sanitized
- [ ] attachment caches contained in app sandbox
- [ ] third-party notices complete

### K3. Nova 14 acceptance run

- [ ] install signed debug/release candidate through DevEco/HDC
- [ ] run all PRD acceptance criteria
- [ ] airplane mode/reconnect
- [ ] background/foreground and process interruption
- [ ] camera/photo picker
- [ ] dark mode, large font, reduced motion
- [ ] Sol/Terra and all three efforts
- [ ] automatic search with clickable sources
- [ ] clear-data and reset-config behavior

Example device commands after HDC is configured:

```powershell
hdc list targets
hdc install -r <path-to-hap>
hdc shell aa start -a EntryAbility -b com.monas.tangbao
```

### K4. Final review artifacts

- [ ] update README with setup, build, signing and privacy notes
- [ ] update project-specific Trellis specs with conventions learned during implementation
- [ ] attach sanitized screenshots and test summary to task research/results
- [ ] run `trellis-check`
- [ ] user reviews installed app before task archive

## 13. High-Risk Files and Rollback Points

| Area | Risk | Rollback point |
|---|---|---|
| `build-profile.json5` / signing | build or secret leakage | keep signing material local; revert config-only changes |
| Asset Store adapter | lost/unreadable keys | never delete old alias until new value verified |
| RDB schema/migrations | local history loss | migration tests; backup test DB; no destructive auto-recreate |
| SSE decoder | truncated/duplicated output | fixture suite from arbitrary chunk splits |
| Responses request builder | provider incompatibility | capability flags and narrow field fallback |
| Markdown dependency | API/ABI crash | adapter fallback to simple native text renderer |
| Media preview dependency | gesture/API conflict | remove dependency without changing attachment domain |
| Image normalizer | memory/size failures | bounded decode/scale and per-file cleanup |
| Search fallback | duplicate paid request | retry only on verified tool incompatibility, max once |

## 14. Completion Gate Before `task.py start`

- [ ] User has reviewed `prd.md`, `design.md`, and `implement.md`.
- [ ] User explicitly approves implementation.
- [ ] Toolchain upgrade is feasible and signing path is understood.
- [ ] No blocking product question remains.
- [ ] Research findings remain linked from the design/plan.
- [ ] Because Codex is inline mode, no `implement.jsonl`/`check.jsonl` curation gate is required.
