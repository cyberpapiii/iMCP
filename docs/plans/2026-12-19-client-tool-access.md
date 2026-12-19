# Client tool access and Plug discovery

Design only. No change to approvals, identity storage, agents or gateway configuration.

## Authority

The app owns authorization. A paired public identity already verified on this connection selects one profile. Never use a display name, claimed agent ID, or a Plug request argument as identity. Agents sharing one CLI identity share its ceiling. Separate them only by explicitly pairing separate identities through the existing flow. No silent key rotation. For a gateway with one key, enforce the most restrictive shared set in iMCP. Plug may narrow that set.

Keep existing pairings compatible until the owner explicitly assigns a policy. New pairings show the requested tools and offer read-only, selected tools or all enabled. An ephemeral approval applies to this connection only. A read failure for a configured policy denies access. Explicit allowlists never grow when tools are added. Maintain a reviewed set of safe reads in the registry. An annotation alone cannot grant access. Separate private data reads, live capture, outbound requests and actions like ringing a device or running a shortcut. Show those distinctions and the exact effective list before approval.

## Enforcement and invalidation

Intersect profile, enabled services and the catalog. Check OS authorization separately so an allowed tool can still explain a missing grant. Apply one resolver to list, direct calls, asynchronous work, results and future resources. Recheck immediately before side effects after any grant wait. Return the same unknown-tool response for hidden and nonexistent names. Bind tasks to the originating connection and policy generation. On narrowing, invalidate affected results and queued work before sending list-change notifications. Never replay a write. Already-started external effects may finish.

Cache only visible definitions by identity, policy generation, service generation and negotiated revision. Never share values or private data. Invalidate on pairing changes, revocation, service changes or catalog replacement. A missed notification may delay discovery up to the private TTL. Calls always recheck. Use the existing serialized paired-client writer and versioned policy records. Reject stale saves. Rollback must preserve restrictions or disable the restricted identity before reverting to a binary that cannot enforce them.

## Progressive disclosure

Keep native tools for small catalogs. For large Plug catalogs, search visible names and short descriptions locally, return at most five ranked matches and fetch exact input and output schemas on selection. Route by stable fully qualified name. On a stale lookup refresh once before execution. Never retry a dispatched action. No code runner, automatic broadening, new proxy or extra hop for direct clients.

## Decision gates

Replay identical synthetic goals against direct and gateway discovery. Measure schema tokens, wrong-tool rate, end-to-end p95, round trips and success. Require zero hidden-name leaks and zero unauthorized executions across two profiles, shared gateway identity, revocation mid-call, cached lists, lost notifications, failed policy reads and reconnects. Enable search only where lower context cost outweighs added calls. Pilot with a separate fixture pairing before any opt-in rollout.
