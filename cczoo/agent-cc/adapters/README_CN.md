<div align="right">
  <a href="./README.md">English</a>
</div>

# Agent-CC 适配器

Agent-CC 适配器提供了将各类 AI Agent、本地大模型与机密计算（Intel TDX）及可信核心服务集成的参考实现。

## 可用适配器

- **OpenClaw**
  - 容器化部署与安全沙箱：[中文指南](OpenClaw/openclaw_container_protection_CN.md) | [English](OpenClaw/openclaw_container_protection.md)
  - A2S 安全通信与本地模型接入：[中文指南](OpenClaw/openclaw_to_service_protection_CN.md) | [English](OpenClaw/openclaw_to_service_protection.md)
- **Ollama**：本地大模型服务（Loopback 单 TD 部署与容器接入）— [指南](Ollama/README.md)
- **Hermes**：Hermes Agent 在 TDX TDVM 中的原生部署与加密存储 — [指南](Hermes/README.md)
- **OpenViking**：基于 TC-API `nginx-spiffe` profile 与 LUKS 加密卷的工作负载证明部署 — [指南](OpenViking/README.md)
- **CoCo TDX**：基于 Confidential Containers / Kata TDX 运行 AI Agent（含 OpenClaw 与 NanoBot）— [指南](coco_tdx/README.md)
- **nano_bot**：基于 CoCo + Kata + Linux guest kernel + TDX 的聊天机器人工作负载 — [指南](nano_bot/README.md)

## 相关核心服务

- [`TC API`](../core/tc_api/README.md) - TC API 与构建到运行时的信任链控制
- [`可信日志 (TLog)`](../core/tlog/README.md) - 不可篡改签名证据与审计日志
- [`Argus`](../core/argus/README.md) - A2S 可信通信与运行时证明校验
- [`SPIRE TDX 身份集成`](../core/spire/README.md) - 基于 TDX 证明的 SPIFFE 节点与工作负载身份体系