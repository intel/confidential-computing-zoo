// Copyright (c) 2026 Intel Corporation
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//    http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

//! Argus v1 - Application-non-invasive runtime trust verification framework
//!
//! This library provides Intel TDX quote verification for agent-to-service
//! communication. It enables callers to verify that peer services run in
//! expected Intel TDX trusted execution environments.
//!
//! # Core Components
//!
//! - [`ArgusEngine`] - Main facade for end-to-end target verification
//! - [`EvidenceEngine`] - Service-side evidence generation
//! - [`RaAdapter`] - TDX verifier abstraction
//! - [`PolicyEvaluator`] - Caller-side policy evaluation
//!
//! # Usage
//!
//! ```rust
//! use argus::{ArgusEngine, TargetService, GuardContext, engine::MockEvidenceFetcher, policy::AllowAllPolicyEvaluator, verifier::MockRaAdapter};
//! use std::sync::Arc;
//!
//! #[tokio::main]
//! async fn main() -> anyhow::Result<()> {
//!     // Create engine with mock evidence and verification for testing
//!     // In production, use ArgusEngine::new() with a real EvidenceFetcherHttp
//!     let engine = ArgusEngine::with_components(
//!         Arc::new(MockEvidenceFetcher::new()),
//!         Arc::new(MockRaAdapter::default()),
//!         Arc::new(AllowAllPolicyEvaluator::new()),
//!     );
//!     let target = TargetService::new("my-service", "https://my-service.local");
//!     let context = GuardContext::new("caller-1", vec![]);
//!
//!     let decision = engine.verify_target(&target, &context).await?;
//!     println!("Decision: {:?}", decision);
//!     Ok(())
//! }
//! ```

pub mod types;
pub mod errors;
pub mod engine;
pub mod verifier;
pub mod policy;
pub mod binding;
pub mod service;
pub mod tc_api_client;
mod crypto_verifier;
pub mod tdx_verifier;

pub use errors::{ArgusError, EvidenceError, Result};
pub use types::*;
pub use engine::{ArgusEngine, EvidenceFetcher, MockEvidenceFetcher, RaVerifier, PolicyEvaluatorTrait};
pub use binding::ServiceRuntimeBinding;
pub use verifier::RaAdapter;
pub use policy::{PolicyEvaluator, AllowAllPolicyEvaluator, DenyAllPolicyEvaluator, ConfigurablePolicyEvaluator, PolicyConfig, CompositeRequirementConfig};
pub use service::EvidenceEngine;
pub use tc_api_client::{TcApiClient, ServiceMetadataFetcher, ServiceMetadataResponse};