# Contract: Edge Function `ai-gateway`

**Status**: Base contract approved in [PR #47](https://github.com/anjahubac/tavli/pull/47);
quota reservation merged in [PR #124](https://github.com/anjahubac/tavli/pull/124).
Authenticated model discovery, OpenAI opt-in and the Flutter transport are merged
to dev in [PR #127](https://github.com/anjahubac/tavli/pull/127). Persistence of client-side quota pauses and release
verification remain open.
**Author**: Dev 2 | **Reviewer**: Dev 4 (TRELLO-36: request and error format)
**Date**: 2026-11-17 | **Builds on**: [spike-photo-timing.md](../spike-photo-timing.md)
(decision A), [AI response contract](../../014-ai-response-contracts/contracts/ai-response-contract.md)

## Purpose

Previously distributed builds may contain compiled AI keys from
`--dart-define-from-file`. The gateway build reads shared keys only in Supabase
Edge Functions. A signed-in app
sends built-in AI requests to `ai-gateway`, which checks the caller and the
limits, makes one provider call and returns the model's text.

Keys a user enters in settings (BYOK) stay on the device. The app calls the
provider directly for tasks that support those keys. The proposed
`fasting_question` task requires the gateway for retrieval and validation.

## Request

`POST /functions/v1/ai-gateway` with `Authorization: Bearer <user access token>`
(`functions.invoke`), `verify_jwt = true`, JSON body:

```jsonc
{
  "task": "recipe_from_image",          // see Tasks
  "model": "gemini/gemini-flash-lite-latest", // "<provider>/<model>", see Models
  "system": "You are the cooking assistant…",
  "prompt": "Read the recipe from this image…",
  "images": ["data:image/jpeg;base64,…"], // vision tasks only, at most 1
  "temperature": 0.1                     // optional, 0–1
}
```

The app keeps building prompts (`lib/ai/prompts.dart`,
`lib/ai/meal_plan_prompts.dart`) and keeps validating responses with the 014
validator; the gateway does not parse recipes.

### Tasks

| `task` | Kind | Caller today |
| --- | --- | --- |
| `recipe_from_image` | vision | `RecipeAI.fromImage` |
| `recipe_from_name` | text | `RecipeAI.fromDishName` |
| `recipe_refine` | text | `RecipeAI.refine` |
| `plan_outline` | text | `MealPlanAI` outline |
| `recipe_summaries` | text | `MealPlanAI` summaries |
| `recipe_image_description` | text | `RecipeAI.describeImage` (recipe without a description) |
| `recipe_image` | image | `RecipeImageClient` (see Recipe images) |
| `pantry_from_photo` | vision | `PantryAI.fromPhoto` (spec 022) |
| `recipe_from_cookbook` | text | `RecipeAI.fromCookbookAnswer` (Kuvari: save as recipe) |
| `voice_draft_actions` | text | `VoiceAgent.interpret` (spec 027) |

Any other value is `400 bad_request`. A new AI feature adds its task here first.

### Recipe images (`recipe_image`)

Task-specific body; any other field is `400 bad_request`, over 4096 characters
is `413 too_large`:

```json
{"task": "recipe_image", "recipeId": "<id>", "description": "<English text>"}
```

The server trims the description to 600 characters, appends a fixed style and
makes one FLUX schnell call. The app never sends a model, URL, key, style or
household. The household comes from the caller's membership. The JPEG is
checked and stored as `recipe-photos/{household_id}/ai_<uuid>.jpg`.

`ai_image_reserve` applies every limit in one transaction, before the call:
30 distinct recipes per user and UTC day, 3 provider calls per recipe and day,
and a project-wide daily cap that counts every provider call, repeats
included. Usage rows hold no description; deleting an account clears both the
user and the recipe ID, and rows expire after 2 days.

| Status | Body | App |
| --- | --- | --- |
| 200 | `{"file": "ai_<uuid>.jpg", "path": "<household>/<file>"}` | downloads and attaches the image |
| 403 | `{"error": "forbidden"}` (no household) | pauses until resume |
| 429 | `{"error": "quota_exceeded", "limit": "user" or "project", "retryAfterSeconds": n}` | defers the local queue |
| 429 | `{"error": "rate_limited", "retryAfterSeconds": n}` | defers the local queue |
| 502 / 504 | `{"error": "provider_error"}` / `{"error": "timeout"}` | retries, gives up after 3 |
| 503 | `{"error": "disabled"}` | pauses until resume |

The app attaches an AI image only to an AI recipe without an image. A database
trigger also refuses an AI image over any image that is not itself from AI.

### Supabase-backed recipe search (Trello 104 and 105)

Before activating semantic search, the app asks a signed-in member to allow
indexing for the current household. It submits the household UUID as
`{ "task": "recipe_vector_consent", "householdId": "…" }`. The database
checks current membership and records the first consent. The app waits for
`{ "enabled": true }` before enabling semantic search. A failed confirmation
keeps local title search available. The household opt-in persists when the
user disables semantic search on their device and ends when the household
is deleted.

The app can then rank synced recipe vectors through the authenticated gateway:

```json
{
  "task": "recipe_similarity_search",
  "query": "nešto lagano za večeru",
  "recipeIds": ["eligible-local-recipe-id"]
}
```

The gateway accepts up to 500 UTF-16 units and 256 candidate IDs per
request. Before reserving quota or calling the provider it asks Postgres
(`can_search_recipe_vectors`, with the caller's session) whether the caller
belongs to an opted-in household; otherwise it returns
`403 {"error": "forbidden"}` and the query is not sent. It then embeds only
the query and reserves one text quota slot. It calls
Postgres with the caller's session. Postgres verifies household membership
and returns the closest eligible recipes by cosine distance. Flutter applies
its current labels, preparation-time and fasting filters before sending the
candidate IDs. Larger candidate sets use batches of up to 256 IDs. Flutter
combines the batches by distance and shows title matches first, then up to 24
additional ranked results. Recipes waiting for sync or indexing remain
available by title.
For recipes without embeddings and during an outage, the title search uses
the same local data and filters.

The proposed pinned model for this path is Cloudflare Workers AI
[`@cf/baai/bge-m3`](https://developers.cloudflare.com/workers-ai/models/bge-m3/),
with 1,024 dense dimensions. It is multilingual, supports zero data retention
and is available within the [Workers AI Free allocation](https://developers.cloudflare.com/workers-ai/platform/pricing/).
Use a Free plan account to avoid metered overage. It is a different embedding
space from the current cookbook vectors.
A future cookbook integration should query this recipe index with the same
model and must reindex its own corpus before comparing its vectors to these.
A replacement model requires a migration and full rebuild of the recipe index.

The Supabase migration tracks recipe and household IDs as pending rows.
The scheduler and worker skip households without recorded consent. The
claim operation returns recipe text only for an opted-in household.
Changes to names, ingredients, label values or preparation time invalidate the
previous vector, and deletion removes the row. The indexer claims up to 16
pending recipes per invocation and sends titles, ingredient names, labels and
preparation minutes only. It excludes ownership IDs, steps and photos from
the provider request. The indexer retries unfinished work after the ten-minute
lease expires. An edit during indexing invalidates the in-flight lease.

Rollout requires project owner review of the provider/data processing choice.
Configure `AI_RECIPE_VECTOR_ACCOUNT` and a Workers AI scoped
`AI_RECIPE_VECTOR_TOKEN` in Edge Function Secrets. Set matching dedicated
`RECIPE_VECTOR_INDEX_TOKEN` (Edge secret) and `recipe_vector_index_token`
(Vault), plus `recipe_vector_index_url` (the project base URL in Vault).
The scheduled worker stays inactive without the Vault entries and the shared
`AI_RECIPE_VECTORS_ENABLED=1` Edge switch. Disabling the switch stops both
indexing and semantic queries and preserves the queue for a restart. The
global `AI_GATEWAY_DISABLED=1` switch also stops provider work. Verify on
synthetic dev recipes before enabling the real backfill. Provider responses,
recipe text and tokens are excluded from diagnostic logs.

Serbian UI strings include “Pretraga preko Cloudflare-a”, “Dozvoli indeksiranje” and “Cloudflare je trenutno ograničio broj zahteva.
Pokušaj kasnije.” Offline search displays “Veza sa AI pretragom nije dostupna.
Pretražujemo po nazivu.”

### Proposed extension for spec 035

`fasting_question` is a text task with a task-specific body:

```json
{
  "task": "fasting_question",
  "model": "gemini/gemini-flash-lite-latest",
  "question": "Kada počinje Božićni post?",
  "civilDate": "2026-11-12"
}
```

Use the same authenticated endpoint and allowlist. Validate a non-blank bounded
`question` and a valid Gregorian `civilDate` in `YYYY-MM-DD` form. Reject
caller-supplied prompts and images. Apply limits before embedding or generation.
035 Q5 must define the question size, per-task budget, and accounting for
embedding and router retries in `ai_calls`. Each attempt has at most one
generation call. `AIRouter` selects the next model if fallback applies.

The gateway scopes retrieval to the fasting reference corpus before ranking,
builds the prompt, and validates the model's selected references against the
retrieved facts or passages. For calendar claims, verify the requested event,
occurrence and field, then render dates from the canonical facts on the server.
Sources come from the validated records. Return HTTP 200 with
`{status: "answered", content, model, sources}`, where `sources` is an array
of `{id, label}` objects. If there is no relevant material or a selection
fails validation, return HTTP 200 with
`{status: "unknown", content: "ne znam", model, sources: []}`. Either
outcome completes the question. Use the standard typed errors for transport
and quota failures. The model receives question and context as data. User
provider keys stay on the device and this task uses gateway credentials.

### Models

The gateway has an ordered allowlist of `<provider>/<model>` IDs for each kind.
It preserves the existing provider order with Groq
`qwen/qwen3.8-27b` (`qwen/qwen3.6-27b` is no longer served by Groq)
in place of the
[retired Maverick model](https://console.groq.com/docs/deprecations)
in the vision chain. Attempt deadlines are 30 s by default and 60 s for
Gemini Pro and `openai/default`. Provider credentials determine which
entries are available in each environment.

Provider base URLs live in the gateway; the request never contains a URL, a key
or a provider endpoint (spec 015 SC-001).

## Behaviour

1. Accept `GET` and `POST`; otherwise return `405`.
2. Resolve the caller through the Supabase Auth user endpoint with the
   session token; no signed-in, non-anonymous user → `401`.
   An authenticated `GET` returns the model chains below.
3. Validate the body: known `task`, allowlisted `model`, model kind matches the
   task kind, size limits below → else `400` or `413`. No provider call.
4. Reserve quota atomically (see Reservation) → `429 quota_exceeded` or
   `429 busy`, with no provider call. A request rejected in steps 1–3 does
   not count.
5. Exactly one provider call, `max_tokens` capped at 4096, aborted at the
   model's deadline (see Deadlines). No retry and no fallback inside the
   gateway (decision A): the app's `AIRouter` stays the single retry/fallback
   owner (FR-103).
6. Release the reservation (`finished_at`), whatever the outcome, then return
   the model's text or a typed error.

## Responses

| Status | Body | App mapping (`AIError`) | User sees |
| --- | --- | --- | --- |
| 200 | `{"content": "<model text>", "model": "<provider>/<model>"}` | — | result after 014 validation |
| 400 | `{"error": "bad_request"}` | `BadRequestError`, next model | existing message |
| 401 | any body (see Gateway errors in `AIRouter`) | `GatewayAuthError`: refresh session once and retry; then skip the gateway | “Sesija je istekla. Prijavi se ponovo.” (006 copy) |
| 413 | `{"error": "too_large"}` | Gateway-specific request rejection stops this run before another attempt | existing safe bad-request message |
| 429 | `{"error": "quota_exceeded", "limit": "daily", "kind": "vision" or "text", "retryAfterSeconds": n}` | `GatewayQuotaError`: pause the gateway for this account and kind until `n`; user keys continue | “Limit je trenutno potrošen. Pokušaj malo kasnije.” |
| 429 | `{"error": "quota_exceeded", "limit": "minute" or "global", "retryAfterSeconds": n}` | `GatewayQuotaError`: pause the gateway for this account, both kinds, until `n`; user keys continue | same as above |
| 429 | `{"error": "busy", "retryAfterSeconds": n}` | `GatewayQuotaError` (too many calls at once): same as `minute` | same as above |
| 429 | `{"error": "provider_rate_limited", "retryAfterSeconds": n?}` | `RateLimitError` for this model, next model | — |
| 502 | `{"error": "provider_error"}` | `TransientError`, next model | — |
| 502 | `{"error": "invalid_model_output"}` (`recipe_from_image` only: the answer is not a JSON recipe with title, 1–99 servings, 1–60 named ingredients and optional steps, or `{"error": "not_a_recipe"}`) | `TransientError`, next model | — |
| 503 | `{"error": "model_unavailable"}` | `ModelNotFoundError`, next model | — |
| 503 | `{"error": "gateway_unavailable"}` (proposed for the emergency stop) | Skip gateway models for this request. Direct user-key attempts remain eligible for tasks that support them. | existing AI-unavailable message if no eligible attempt succeeds |
| 504 | `{"error": "timeout"}` | `TransientError(isTimeout: true)`, next model | — |
| 500 | `{"error": "internal"}` | `TransientError`, next model | — |

Error bodies never contain provider responses, prompts, keys or stack traces
(012). Any response whose body is not one of the typed bodies above (for
example a platform error returned before the function runs) maps by status:
`401` as above, everything else to `TransientError`, next model.

### Gateway errors in `AIRouter`

Today `AIRouter` treats every `RateLimitError` as a per-model limit (it pauses
that model and tries the next) and every `AuthError` as a bad key. Both are
wrong for the gateway, so the client slice adds two `AIError` subtypes that
only the gateway path throws:

- `GatewayQuotaError(retryAfter, kind?)`: the router pauses the gateway (every
  model with `KeyOrigin.builtIn`) until `retryAfter`, keyed by the **signed-in
  account id** and the **request kind** (`vision` or `text`, from
  `AIRequest.kind`). A `daily` limit carries the kind from the body and pauses
  only that kind, so a used-up photo limit does not block text recipes or
  plans; `minute`, `global` and `busy` pause both kinds. The pause is
  device-local and survives an app restart, but it never applies to another
  account signed in on the same device, and signing out does not clear it for
  the account that hit it. Today's `ModelStatuses` table is per device and per
  model, so the client slice stores these pauses separately (account id, kind,
  until) with its own drift migration and test; per-model cooldowns stay where
  they are. It does not pause any user key. The loop continues, so models with
  a user key (BYOK) are still tried; if none exists,
  `AllModelsExhausted.nextAvailableAt` reports the quota reset.
- `GatewayAuthError`: Supabase can reject the token with `401` before the
  function runs, with a platform body instead of
  `{"error": "unauthorized"}` ([auth headers](https://supabase.com/docs/guides/functions/auth-headers)),
  so the client decides on the status alone. It refreshes the session once and
  repeats the same call; a second `401` skips the gateway for the rest of this
  run without marking a key invalid. The one refresh/replay allowance covers
  discovery and completion together. A changed account cancels the old run
  instead of replaying with a different token. User keys remain eligible if
  the original account is still active. If every model fails, the user sees
  the session message.

Existing per-model handling (`provider_rate_limited`, `model_unavailable`,
timeouts) is unchanged.

### Model chain and `openai/default`

Authenticated `GET /functions/v1/ai-gateway` returns
`{"text": ["<provider>/<model>"], "vision": ["<provider>/<model>"]}`. Each
array contains the ordered built-in models with configured credentials. The
endpoint makes no provider call and consumes no AI quota. Clients can read
the chains when starting an AI run; the server still checks each requested
model and its credentials on POST. No provider keys or private configuration
are returned.

OpenAI is disabled by default. When `AI_OPENAI_ENABLED=1`, `OPENAI_API_KEY`
and `OPENAI_MODEL` are all configured, `openai/default` is first in both
built-in chains. It is reserved for gateway credentials. Try eligible user
keys directly in the user's model order before walking the server-ordered
shared chain. The Flutter slice handles both chains and falls back among the
remaining eligible models. Requests for an allowlisted
model with missing credentials return `503 model_unavailable` before quota
reservation.

### Provider order (`AI_PROVIDER_ORDER`)

The order of the built-in chains can be changed per project without a code
change or app release, with the optional secret `AI_PROVIDER_ORDER`: a
comma-separated list of provider names (`openai`, `gemini`, `groq`,
`openrouter`), for example `openai,gemini,groq,openrouter`.

- Unset or empty (or no known name in it): the chains above, unchanged. This
  is the `tavli-dev` setting.
- Set: models are grouped by provider in the listed order; each provider keeps
  its own model order from the chains above. Providers that are not listed
  follow in their default order, so a short list never removes a model. To
  turn a provider off, remove its key instead.
- Names are trimmed and case-insensitive; duplicates are ignored. Unknown
  names are ignored and logged as `ai_provider_order_ignored <names>` on
  `GET`, so a typo is visible in the function logs.
- A provider without its key (or OpenAI without `AI_OPENAI_ENABLED=1` and
  `OPENAI_MODEL`) is skipped, so the next provider in the list comes first.
- The same order is used by `GET` (the list the app walks), by the `POST`
  allowlist and by the server-side `cookbook-ask` text chain.

Verification on a real project: the `GET` response lists the effective order,
and every `POST` answer carries `model` and logs one line
`ai_gateway_call model=<provider>/<model> status=<status>` (no prompt, output,
token or key), visible in the dashboard under Edge Functions → `ai-gateway` →
Logs.

### Deadlines

Each allowlisted model has one timeout, the same value on both sides: the
gateway aborts the provider call at that timeout and answers `504 timeout`;
the client waits that timeout plus 15 s (function start, network, upload of a
photo) before it gives up and moves on. In the normal case the gateway
answers first, so the router does not start a fallback while the gateway's
attempt is still running; the client-first case is covered below. With the
current models the longest wait is 60 + 15 = 75 s,
under the 150 s Edge Function limit measured in the spike. Clients must match
these deadlines for the gateway model IDs.

If the client still times out first (a slow network or a stalled upload), it
treats the call as `TransientError(isTimeout: true)` and moves to the next
model, as today; it does not retry the same model. The gateway call keeps
running until its own deadline: it has already reserved its quota row, so it
counts as one call, and it releases the row when it finishes (or the 90 s
expiry applies). Its answer is discarded, never shown or saved. The
abandoned call and the next model's call can be in flight together, which is
why the per-user in-flight limit is 2 and not 1.

## Limits (Q1 proposal)

| Limit | Value | Why |
| --- | --- | --- |
| Body size | ≤ 1,500,000 bytes | client downscales photos to ≤ 383 KB JPEG (spike) |
| Images | ≤ 1, `image/jpeg` or `image/png` data URL, vision tasks only, up to 16 MP | photo import sends one |
| `system` + `prompt` | ≤ 40 000 characters | refine sends the whole recipe; outline sends ≤ 60 library titles |
| Output | Provider completion limit ≤ 4096 tokens | largest answer is 3 recipe summaries |
| Per user per UTC day | 30 vision + 150 text provider calls | a monthly plan is about 12 text calls, ×2 with retries |
| Per user per minute | 20 calls | stops loops and scripts |
| Per user at once | 2 calls in flight | a plan runs its calls one after another; more means a loop or script |
| All users per UTC day | 2 000 provider calls | shared cost ceiling for the paid key, whatever the number of users |

Every provider call counts, including one the router retries, because each
one costs. The numbers are environment settings (`AI_DAILY_VISION_LIMIT`,
`AI_DAILY_TEXT_LIMIT`, `AI_PER_MINUTE_LIMIT`, `AI_CONCURRENT_LIMIT`,
`AI_GLOBAL_DAILY_LIMIT`) with these defaults, so they can change without a
deploy. The cost ceiling counts calls, not money: with one paid model and
`max_tokens` capped, calls × the largest request bounds the daily cost, and
the provider's own spending limit stays the last line of defence.

### Reservation

Every limit is checked and consumed in one database transaction before the
provider call, so parallel requests cannot all pass the check and then all
spend:

- Table `ai_calls`: `id`, `user_id` (nullable, see account deletion),
  `kind` (`vision` or `text`), `started_at`, `finished_at` (null while in
  flight). One row per provider call; no prompt, model output or model name.
- `ai_reserve(user_id, kind)`, `security definer`, executable by
  `service_role` only. It takes a transaction-scoped advisory lock, counts the
  user's rows started in the last minute, today (UTC) for that kind and still
  in flight, plus all rows started today, and either inserts the row and
  returns its id, or returns which limit failed and when it frees up
  (`retryAfterSeconds`). A failed reservation inserts nothing.
- `ai_release(id)` sets `finished_at`. A row still in flight 90 s after
  `started_at` (longest deadline plus margin) no longer counts as in flight,
  so a crashed function cannot block the user; it still counts toward the
  minute and day limits.
- The lock is global, so reservations run one at a time. Each is a few index
  reads and one insert, which is fine at team scale; per-user locks plus a
  separate global counter are the upgrade if it ever becomes a bottleneck.
- Rows older than 2 days are deleted by the reservation function itself; no
  scheduled job is needed.

**Account deletion.** `delete_account_data` does not delete the account's
`ai_calls` rows; it sets their `user_id` to `null` (the foreign key is
`on delete set null`). The rows then hold no personal data (kind and times
only), still count toward the shared daily limit, and disappear with the
normal 2-day cleanup. Deleting an account therefore cannot reset the shared
count. A new account gets fresh per-user limits; that is accepted, because the
shared limit still bounds the total cost.

`authenticated` gets no access to the table or the functions. They are created
in a later slice with RLS enabled, explicit grants and a pgTAP test: two
accounts, each limit, parallel reservations past the limit, an expired
in-flight row, and account deletion keeping the shared count while removing
the user id.

## Secrets (set manually, never in the repo or chat)

Dev 4 (Anja) sets them in the Supabase dashboard, project → Edge Functions →
Secrets, first for `tavli-dev`, later for production. Agents never set, read or
print them.

| Name | Needed for | `tavli-dev` | Production |
| --- | --- | --- | --- |
| `GEMINI_API_KEY` | Gemini models | yes (free key, testing) | optional |
| `GROQ_API_KEY` | Groq models | if available (free) | optional |
| `OPENROUTER_API_KEY` | OpenRouter models | if available (free) | optional |
| `OPENAI_API_KEY` | OpenAI models (D3) | optional | optional, when enabling OpenAI |
| `OPENAI_MODEL` | model behind `openai/default` (D3) | with the OpenAI key | with the OpenAI key |
| `AI_OPENAI_ENABLED` | opts in to OpenAI when set to `1` | unset initially | unset initially |
| `AI_PROVIDER_ORDER` | built-in provider order, comma-separated (see Provider order) | unset (default order) | `openai,gemini,groq,openrouter` |

`SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` come from the platform, as for
`delete-account`. Rotation: replace the secret in the dashboard; no deploy or
app release. Emergency stop: remove the provider's secret (its models return
`503 model_unavailable`), or set `AI_GATEWAY_DISABLED=1` (every call returns
`503`, with `gateway_unavailable` proposed above).

## Privacy and logging

The gateway never logs tokens, prompts, images, model output or keys. It may
log the task, model, status and duration. `ai_calls` holds only user id, kind
and start/finish times, loses the user id when the account is deleted, and is
deleted after 2 days.

## Client changes (later slice)

- A built-in credential no longer carries a key; the chat client sends the
  request to `ai-gateway` instead of the provider. User keys keep the direct
  path for tasks that support them. User model order, per-model cooldowns and
  the 014 validator are unchanged. The router reads the built-in model
  order from authenticated GET and supports the advertised model IDs.
- `GatewayQuotaError` and `GatewayAuthError` with the router handling in
  Gateway errors in `AIRouter`, the per-account, per-kind pause store, the
  gateway deadline from Deadlines, and support for `openai/default`.
- Cutover (FR-104): `BuiltInKeys` and the key entries of `secrets.example.json`
  are removed ([PR #157](https://github.com/anjahubac/tavli/pull/157)); still open: a check proves the built app contains
  no provider key.

## Delivery slices

1. This contract (docs only), approved by Dev 4.
2. `ai_calls` migration + `ai_reserve`/`ai_release` + pgTAP test.
3. `ai-gateway` function with tests using a fake provider, and its deploy line
   in `deploy-supabase.yml`.
4. Client: gateway path in the chat client, the two gateway errors and their
   router handling, tests with the fake adapter (quota with and without a user
   key, `401` with a platform body, refresh then success, deadline).
5. Cutover: remove built-in keys from the app, docs and release checklist.

Run the fake gateway suite with `deno test supabase/functions/ai-gateway`.
The local Supabase integration verifies real session handling and quota RPCs
with synthetic users and fake AI. Hosted deployments use
`deploy-supabase.yml`.

The later recipe-artwork feature needs its own queue, quota and storage
ownership agreement. This gateway accepts recipe photos as input and
returns text.

## Decisions

| # | Question | Proposal | Owner |
| --- | --- | --- | --- |
| D1 | Who builds prompts | The app sends `system`/`prompt`; the gateway checks task, model, size and quota. Server-side prompt templates would stop arbitrary prompts but move all prompt code to TypeScript; deferred. Accepted risk: a signed-in user can send any prompt within their quota. | Dev 2, review Dev 4 |
| D2 | Limits | Values in Limits above | Dev 2 + Dev 4 |
| D3 | Paid provider and model | OpenAI as `openai/default`, one model for vision and text, resolved from `OPENAI_MODEL` on the server. Choice: a fast small (mini-class) multimodal model, picked by running the TRELLO-35 photo set, a few dish-name recipes and one plan through 2–3 candidates once the key exists (errors, time, cost per request). Reasoning models only at their lowest effort, because of the 60 s deadline: the gateway sends `reasoning_effort: none` to OpenAI, so `OPENAI_MODEL` must accept it (a model without it, e.g. `gpt-4o-mini`, would reject the request). The app needs no OpenAI client, because only the gateway calls it. | team (2026-11-17), model pick pending the test |
| D4 | Free keys | Stay available for testing as gateway secrets on `tavli-dev`; removed from the app build at cutover | team (2026-11-17) |
| D6 | Personal keys (free or paid) | Personal keys never go through the gateway: they stay on the device and are called directly, before the shared gateway path, in the order of spec 004 (paid first by default, a toggle on the key list changes it). The gateway's own paid OpenAI key and its limits apply only to built-in access. A personal OpenAI key needs a model id on the device (the gateway's `openai/default` is server-side): one model id in the chain config, `gpt-6-luna`, at its lowest reasoning effort (`none`) and without `temperature`; a trial with a real key is pending. This changes D3's "the app needs no OpenAI client": personal keys are called by the app's own OpenAI-compatible client. | team (2026-11-23), model by Anja (2026-11-24) |
| D5 | Sync vs queue | Synchronous, one model attempt per call (spike decision A) | team (Q2) |
