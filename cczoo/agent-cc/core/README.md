# Agent-CC Core Services

This directory contains the shared Agent-CC core service stack referenced from the project root. It is the implementation area for the build-to-runtime integrity path and the common trust infrastructure consumed by adapters.

## Core Services Layout

| Directory | Description |
|-----------|-------------|
| [`tc_api/`](tc_api/README.md) | Trusted build/publish/launch control path (for build-to-runtime verification and policy enforcement) |
| [`tlog/`](tlog/README.md) | Immutable, signed runtime evidence and audit trail |
| [`argus/`](argus/README.md) | Runtime trust verification framework for agent-to-service (A2S) and service-to-service (S2S) communication |
| [`spire/`](spire/README.md) | TDX-backed SPIRE Node and Workload Attestation plugins, SPIFFE Helper, and Trustee integration |
| `tdx-quote/` | Rust library for Intel TDX Quote generation |
| `trust-service/` | Shared attestation support service (AA, ASR, CDH) used by the core stack |
| `config/` | Shared operational scripts and configuration such as `dev-up.sh`, `nginx.conf`, encrypted VFS helpers, and trust-service wrapper scripts |
| `openspec/` | Core-scope change proposals, archived changes, and layout specifications |
