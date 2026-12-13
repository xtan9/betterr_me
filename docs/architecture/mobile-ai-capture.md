# Issue 13: native AI capture

Approved issue #13 and iOS MVP scope; #12 TestFlight/device delivery is explicitly deferred by the user. Tests use the already approved authenticated command/route boundaries, constrained persistence/ownership/rollback checks and native UI/browser flows.

Use a separate native assistant endpoint with verified Supabase bearer authentication and the existing server-side LLM provider/model configuration and rate limits. It has no web memory, web search, unrelated history or mutation tools. The request includes the current conversation and explicit AI consent. Read only owner tasks/projects and preferences needed for capture. Reject missing/expired credentials; never use a service-role client for native user operations. Keep provider keys server-side and diagnostics free of task/chat/appointment text.

AI starts off. Explain the context disclosure before enabling it; manual tabs always remain available. Bound conversation/request/output sizes and surface service loss/rate limits. Retain an interrupted request's identity for retry, including across app restart, and permit abandoning a proposal without changing the plan.

The model emits validated task/project/child-task or routine capture intentions, or a clarification message. Ambiguous record identity and outcome-complete versus session-end intent require clarification; this slice does not let the model complete or stop work. Existing-record IDs must come from the supplied owner context. The server derives expected versions and exact before/after previews, and assigns proposal/item IDs. New records receive database IDs during acceptance, linked by stable proposal item IDs. Child tasks may reference an existing project or a project addition in the same proposal.

Persist one owner-private proposal per request UUID with a request fingerprint, immutable body, version, expiry, and acceptance state. Retrying the same request returns the existing preview; concurrent generation can only persist one winner. Preview storage makes no task/project/calendar changes. Acceptance locks the proposal and referenced records, rejects stale versions, then invokes shared task/project/routine commands inside one transaction. Any failed item rolls back every mutation and receipt. The model has no arbitrary SQL or generic command escape hatch. Rejecting changes only proposal state.

Apply backend schema and native endpoint before client rollout; roll clients back first and retain proposal receipts/history. Verify malformed output, ownership, stale proposals, parent-child relationships, duplicates, all-or-nothing failure, interrupted requests, service loss/limits, bilingual copy and AI-off/manual operation. Live-gateway, hosted rollout and physical-device evidence must be reported separately from controlled-provider/local tests.
Native JWT route policy: `/api/mobile/assistant` deliberately accepts only a verified Supabase user bearer token through `authenticateNativeRequest`; it does not opt into the web cookie, API-key, MCP or admin credential fallback chain. The authentication route-contract exception names this exact endpoint; behavior tests verify rejection of invalid identity and use of an owner-scoped public client.


## Current mobile Coach capabilities

The Training Coach and Life Planner share the authenticated mobile Assistant API. Both can request the following records when a conversation needs them. The web chat and MCP registries have separate contracts.

| App area | What a Coach can read | Changes available in chat |
| --- | --- | --- |
| Tasks and priorities | Unfinished task context, open task title search and ordered priorities for a date | Preview task creation, including a timed task, and edits to a task’s title, estimate or due date. Guided planning handles supported priority and calendar changes. |
| Calendar and routines | A day’s BetterRMe events, recurring reservations and routine occurrences, including anytime and period placement. Connected Google calendars use their existing read path. | Preview a recurring timed routine or supported calendar plan. |
| Train | Recent saved workouts, performed sets, recent sessions for a named or selected exercise (including working-set comparisons at equal load, reps or assistance), workout template targets and the training occurrences scheduled for a day | Preview a one-off training occurrence and optionally attach an eligible template. Review and save working-set targets for a selected occurrence. The Train screens handle saving templates, logging sets, completing a session and correcting history. |
| Habits | Active habits by name, weekly day outcomes and counts of urges, resisted and actual occurrences | Review a dated entry and confirm it. A correction to the preceding entry uses the same identity and moves a saved entry in one transaction. |
| Sleep | Saved recurring bedtime, wake time, timezone and effective date | A requested recurring schedule change opens the Sleep editor with the proposed clocks and, for changes to an existing schedule, the requested effective date. The user reviews, handles any conflicts and saves. A dated request opens the individual night. Asking for an alarm also requires the phone to confirm native scheduling for that wake. |
| Focus and App Limits | Synced completed Focus sessions, recorded focus time and dated App Limit observations | Focus and Screen Time controls handle live sessions and enforcement. |
| Device records | The iPhone holds HealthKit sleep stages, scores, overnight vitals, Watch activities and local wake/preparation records | Their device screens handle recording, source selection and permissions. |

Exercise history uses the latest three matching workouts by default and supports up to five per page. A workout cursor continues into older sessions. Starting from a selected exercise returns that session plus the requested earlier workouts. Results preserve entered set types and imported measurements. Each derived comparison identifies its working-set condition and the workout dates. Same-name variants require a choice.

### Exercise comparisons and next-workout targets

On supported phones, each exercise comparison links its dated sessions to the original workout and highlights the cited sets. A user can ask to set the working sets for that exercise in an upcoming workout. The phone shows eligible dated workouts, the previous prescription and the proposed load, reps or duration. Explicit confirmation saves the choice for one exercise entry in one occurrence. A session without a comparable working set still links to its record. Plan choices match the requested measurements before the dated list is limited. Starting that occurrence uses the confirmed targets and retains the template’s other set types. Other occurrences and the reusable template keep their own targets.

From a habit day, a recorded exercise session or a measured night, the user can open an editable draft with the relevant coach. A measured night shares only the text the user reviews and sends. The record reference remains scoped to its conversation and suppresses long-term memory extraction.

App reads use the signed-in user’s client. Results identify partial pages and unavailable sources. Chat changes use the existing versioned capture, planning or Sleep editor confirmation. Tool results stay out of long-term memory updates on that turn. Reading a training plan, focus session or sleep schedule never confirms completion of the planned activity. When adding a mobile data feature, check this table and exercise its Coach read and confirmed write paths where applicable.
