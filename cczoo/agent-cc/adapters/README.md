<div align="right">
  <a href="./README_CN.md">中文版</a>
</div>

# Agent-CC Adapters

Agent-CC adapters provide reference implementations for integrating AI agent frameworks, local LLM runtimes, and confidential container workflows with Intel TDX and Agent-CC core trust services.

## Available Adapters

- **OpenClaw**
  - Containerized deployment and tool sandboxing: [Guide](OpenClaw/openclaw_container_protection.md) | [中文](OpenClaw/openclaw_container_protection_CN.md)
  - A2S secure communication and local model integration: [Guide](OpenClaw/openclaw_to_service_protection.md) | [中文](OpenClaw/openclaw_to_service_protection_CN.md)
- **Ollama**: Local LLM service in TDX (loopback single-TD deployment and container integration) — [Guide](Ollama/README.md)
- **Hermes**: Hermes Agent native TDVM deployment with encrypted LUKS storage — [Guide](Hermes/README.md)
- **OpenViking**: Workload-attested deployment using the TC-API `nginx-spiffe` profile, LUKS storage, and mTLS — [Guide](OpenViking/README.md)
- **CoCo TDX**: Running AI agents (including OpenClaw and NanoBot) in Confidential Containers with Intel TDX — [Guide](coco_tdx/README.md)
- **nano_bot**: Chatbot workload on CoCo + Kata + custom Linux guest kernel with Intel TDX — [Guide](nano_bot/README.md)

## Related Core Services

- [`TC API`](../core/tc_api/README.md) - Trusted build-to-runtime control path and policy enforcement
- [`Trusted Log (TLog)`](../core/tlog/README.md) - Immutable, signed runtime evidence and audit trail
- [`Argus`](../core/argus/README.md) - Runtime trust verification for agent-to-service (A2S) communication
- [`SPIRE TDX Identities`](../core/spire/README.md) - TDX-backed SPIFFE node and workload attestation
