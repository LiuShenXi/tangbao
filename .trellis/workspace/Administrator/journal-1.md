# Journal - Administrator (Part 1)

> AI development session journal
> Started: 2026-07-19

---

## 2026-07-20

- 停止继续真机试错，整理并记录剩余阻塞：nova 14 纯文本请求进入
  `request_start` 后无 `http_status`，而 Mac 同形状请求可在约 6–10 秒返回 200。
- 图片链路已加入无 EXIF 容错、Orientation 字符串解析、短读循环、512 KiB 上限、消息附件
  投影与重开恢复；仍缺真实图库多类型图片的干净验收。
- 新增 `research/handoff-known-issues-2026-07-20.md`，记录模拟器优先回归顺序、UI 测试缺口、
  NetworkKit 对照实验和错误映射遗留项。
- 公开远程不提交 API Key 或本机签名材料；正式代码继续使用 Asset Store 持久化模型凭据。
