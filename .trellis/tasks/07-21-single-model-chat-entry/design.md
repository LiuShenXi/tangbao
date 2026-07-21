# 单模型聊天准入设计

## 目标

将“完成配置”的定义从“两枚模型凭据均存在且均已验证”改为“至少一枚已填写的模型凭据通过当前连接测试”，同时保持每个模型独立凭据、独立模型配置和请求时别名解析的安全边界。

## 设计决策

1. **已配置模型是唯一可用模型集合。**
   `ApiKeyVaultPort.has(kind)` 只做属性查询，运行时据此过滤 Terra/Sol profile；不会读取、复制或投影任何密钥字节。
2. **完成 onboarding 只检查已填写的模型。**
   至少一个非空 Key 必须拥有匹配当前字段 revision 的成功 probe；空的另一模型既不要求测试，也不写入 vault。两者都为空仍是无效配置。
3. **聊天模型菜单只渲染可用集合。**
   未配置模型不显示；既有 `lastModelKind` 或历史会话模型若已不可用，下一请求选择回退到首个可用 profile，而历史消息及其模型归属保持不变。
4. **设置保存与删除即时刷新运行时投影。**
   设置服务在保存、清除模型、完成 onboarding 后通知 ChatOrchestrator 重新加载非敏感可用模型集合；正在进行的请求仍持有自己的 selection snapshot，不被回溯改写。

## 数据流与边界

```text
OnboardingPage / SettingsPage
  -> ConfigurationService (current revision + optional Keys)
  -> ApiKeyVault (set/has/remove; never disclose Key)
  -> Preferences (base URL, marker, last model, metadata only)
  -> ChatOrchestrator.refreshConfiguration()
  -> ChatViewState.availableModelKinds + selection
  -> ChatPage popup (render configured choices only)
```

- `ApplicationContainer.initialize()` 的 Ready 条件改为“严格 HTTPS Base URL + 至少一枚凭据存在”。
- `PreferencesChatRuntimeSettings` 接收 `ApiKeyVaultPort`，仅以 `has()` 过滤 `profiles`；不向页面或 orchestrator 提供密钥。
- `ChatViewState` 新增安全的可用模型种类投影。页面只能消费该投影和当前 selection，不能自行访问 vault。
- `ChatRuntimeLifecyclePort` 增加配置刷新命令，供 `ConfigurationService` 以串行方式刷新菜单与回退选择。

## 兼容性与回退

- 现有双模型用户仍会看到 Terra 与 Sol，且各自 Key/effort/模型 ID 不变。
- 单模型用户保存的 `lastModelKind` 指向不可用模型时，运行时选择首个可用模型并持久化该选择；不会借用另一模型 Key。
- 清除其中一个模型不会改变另一个模型的别名或密钥；清除最后一个才使 bootstrap 回到 onboarding。
- 任何 probe、Preferences 或 vault 写入失败都维持既有安全失败语义，且不写入 `onboarding_complete`。

## 验证策略

- 配置契约：Terra-only、Sol-only、双模型、没有有效模型、补充第二模型、清除一个/最后一个模型，以及 revision 失效。
- 编排/界面契约：运行时只暴露已配置 profile；遗留选择回退；聊天菜单不渲染未配置模型。
- 构建：`domainTests` 和完整 `all`。
- 模拟器冒烟：重置配置后，分别仅配置 Terra 或 Sol，确认进入聊天、重启后仍可进入、菜单只出现对应模型；补充另一模型后再确认两项显示。

## 非目标

- 不更改 Base URL HTTPS 校验、Responses 协议、模型固定别名，或新增共享 Key/第三模型。
- 不迁移或暴露现有密钥，不删除历史对话，也不改变历史消息的模型标注。
