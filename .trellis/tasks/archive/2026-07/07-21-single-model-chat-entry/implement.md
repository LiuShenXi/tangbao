# 单模型聊天准入实施计划

## 前置条件

- 保留工作区已有 `.codex/config.toml`、`build-profile.json5` 和 `.DS_Store` 改动。
- 进入代码修改前加载 `trellis-before-dev`，并读取 backend/frontend 相关规格。
- 不在终端、测试、日志或任务文档写入任何实际 API Key。

## 实施步骤

1. **配置服务与启动门禁**
   - 将 `OnboardingCommitInput` 的模型 Key/revision 表达为独立可选候选项。
   - 在 `ConfigurationService.completeOnboarding()` 中验证至少一个非空候选；仅对非空候选要求当前 revision 成功，并只保存这些候选。
   - 以任一 vault alias 存在计算 onboarding marker；`saveSettings()` 和 `clearModelCredential()` 采用相同语义。
   - 修改 `ApplicationContainer.initialize()`，要求严格 Base URL 与至少一个 alias。
   - 更新错误文案，使其表述“至少一个已填写模型”的当前测试，而非两个模型。

2. **运行时可用模型投影与回退**
   - 让 `PreferencesChatRuntimeSettings` 通过 `ApiKeyVaultPort.has()` 过滤 profile。
   - 扩展 `ChatViewState` 和 `ChatRuntimeLifecyclePort`，以安全的可用模型集合刷新选项。
   - 在新建、打开、选择、发送和重试的路径中，对不可用的持久化选择回退到可用 profile；没有可用 profile 时保持安全失败且不发网络请求。
   - 在设置保存/清除/完成 onboarding 后调用运行时刷新；不改写活动请求的 selection snapshot。

3. **ArkUI 配置与聊天菜单**
   - Onboarding 将两个 Key 标示为可选模型配置；完成按钮不将未填模型视为表单错误。
   - Settings 的 ready 路由按“至少一个已配置”计算，并在删除时保持同一规则。
   - ChatPage 按 `ChatViewState` 的可用模型集合渲染 popup，隐藏未配置模型；保留当前可用模型的无障碍标签和最小触控尺寸。

4. **契约测试与规格同步**
   - 用 Terra-only/Sol-only/双模型替换当前“双模型必需”测试，并覆盖补充、删除、过期 revision、启动门禁和回退选择。
   - 扩展 ChatOrchestrator/ChatUi 契约验证可用集合与隐藏菜单行为。
   - 更新 `.trellis/spec/backend/secure-configuration.md` 与 `.trellis/spec/frontend/component-guidelines.md`，描述独立可选凭据和菜单投影契约。

## 验证与回滚

1. 运行 `./scripts/build-macos.sh domainTests`。
2. 运行 `./scripts/build-macos.sh all`。
3. 在已启动 API 24 模拟器上安装新 HAP，执行单 Terra、单 Sol、补充第二模型的冒烟流程；不记录真实凭据。
4. 检查 `git diff --check` 和工作区状态，确认仅任务范围文件改动。
5. 若回归，回滚本任务涉及的准入语义与 UI 投影代码，不影响用户原有签名配置或其他本地改动。
