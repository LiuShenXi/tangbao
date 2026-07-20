# 糖包多代理开发配置

## Roles

| Role | Model | Reasoning | Responsibility |
|---|---|---|---|
| Root / Director | `gpt-5.6-sol` | 继承用户配置（当前 `high`） | 架构、任务拆分、风险决策、冲突处理、最终验收 |
| Implement worker | `gpt-5.6-terra` | `high` | 按指定文件/阶段实现、运行局部检查、报告改动 |
| Check worker | `gpt-5.6-terra` | `high` | 独立审查、自修机械问题、运行全量质量门 |
| Research worker | `gpt-5.6-terra` | `high` | 只读研究并把结果写入 task research 目录 |

## Dispatch Policy

- Root 不直接承担常规编码；只处理无法安全委派的集成、冲突和验收决策。
- 写密集任务原则上一次只运行一个 Implement worker，避免共享工作区冲突。
- 可并行的只读研究、测试分析和资料核查最多使用 2–3 个 worker。
- Implement 完成后必须由独立 Check worker 验收；不能以实现者自检替代。
- Worker 不得继续派生子代理；递归深度固定为 1。
- 每次 dispatch 第一行必须是 `Active task: .trellis/tasks/07-19-harmony-ai-chatbot`。
- 每个 worker 必须获得明确的文件/模块所有权，并被告知不要回退他人改动。
- Root 根据 PRD、design、implement 和验证结果决定接受、返工或回滚。

## Concurrency and Cost

- Codex 子代理线程上限：3。
- Trellis channel worker 上限：3，空闲 5 分钟自动清理。
- 常态编排：1 Implement → 1 Check，顺序执行。
- 只有互不写同一文件的任务才并行；并行不是默认。
- Root 不设置项目级思考强度，继承用户配置；当前用户配置为 `high`。
- 子代理统一使用 `high`，在保持审查质量的同时降低等待时间；不派发无边界的开放任务。

## Runtime Notes

- `.codex/config.toml` 只设置项目模型，不覆盖用户级思考强度，也不设置或复制 provider、Base URL、API Key。
- Desktop Codex 与 VS Code Codex 的连接 profile 仍然独立。
- 当前已经打开的主线程可能不会热加载项目配置变更；新线程/重新加载项目后主代理使用 Sol，并继承用户级思考强度。
- Native Codex subagents use `.codex/agents/trellis-*.toml`.
- Trellis channel workers use `.trellis/agents/{implement,check}.md`; channel runtime inherits project reasoning defaults and pins the worker model to Terra.
