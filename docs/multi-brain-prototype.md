# ORSO multi-brain prototype

## Scope

This branch introduces provider-neutral orchestration primitives only. It does not
implement or simulate vendor login, OAuth, subscription entitlement, quota discovery,
or real API calls. Those require a provider-by-provider compatibility review and
officially supported authentication methods.

## Contract

- A provider exposes its models and an asynchronous completion method.
- Each model declares capabilities, priority, and billing/authentication labels.
- A task context carries user-visible messages and application metadata, not hidden
  chain-of-thought.
- The orchestrator selects by capability and priority.
- Fallback is allowed only for classified quota, rate-limit, availability, or
  authentication failures. Policy and invalid-request failures stop immediately.
- Every provider in a fallback chain receives the same immutable message snapshot.
- A successful completion advances the shared context exactly once.

## Next integration gates

1. Confirm supported ChatGPT account-auth integration and its product restrictions.
2. Confirm Anthropic's permitted Claude Code embedding/use model for ORSO.
3. Confirm whether xAI offers an authorized subscription-entitlement integration;
   otherwise treat xAI API usage as separately billed.
4. Add adapters one at a time, with explicit spend ceilings and opt-in billing.
5. Add persistent task checkpoints and multimodal streaming after text fallback tests.

## Non-goals

No cookie/session extraction, undocumented token reuse, browser scraping, or
automatic API spending. The subscription-auth and API-billing flags are descriptive
capability labels, not proof that a subscription can be consumed by ORSO.
