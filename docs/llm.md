# LLM layer

The code is in `Sources/iView/LLM/`. iView calls providers over raw HTTP with server-sent events, using no SDKs, because there is no official Swift SDK.

In Settings → Models, click **Test** beside a model ID to send a short request directly to that provider and model. Each test uses one request and shows whether the model replied. The vision check includes a small synthetic PNG to verify the model accepts images.

## Roles

Code never names a model. It asks for a **role**, and `LLMService` resolves the role to a provider and model from settings. Live answers pick their role through a **tier** (`AnswerTier`: Fast → fast role; Balanced and Deep → main role, with Deep getting more effort and tokens) chosen per question type by `ModelRouting` (Settings → Models → By question type):

| Role | Used by | Default |
|---|---|---|
| `fast` | Question detection, instant line, verification, small talk | `anthropic` · `claude-haiku-5-5` |
| `main` | Full scripts, refinement, prep, reports, mock questions, Copilot QA, judging | `anthropic` · `claude-sonnet-5-5` |
| `vision` | Screen analysis | `anthropic` · `claude-sonnet-5-5` |

## Presets

Settings → Models and the overlay's **Model** menu offer two built-in `ModelPreset` choices that set all three roles at once (`AppSettings.models`):

| Preset | `fast`, `main`, `vision` | Intended for |
|---|---|---|
| **Default** | `anthropic/claude-haiku-5-5` (fast), `anthropic/claude-sonnet-5-5` (main & vision) | Full technical, behavioral, coding, and system design interviews |
| **Intro / Budget** | `openrouter/deepseek/deepseek-v4.1-flash` for all three roles | Introductions, recruiter screens, and budget runs |

Selecting a preset writes `settings.models` without changing `ModelRouting` or other settings, and any single role can still be customized afterwards (which displays as **Custom**). Switching from a customized role set to a built-in preset preserves those choices in `AppSettings.customModels` and keeps **Custom** selectable in Settings → Models and the overlay's **Model** menu so you can switch back.

## Requests

`LLMRequest` is provider-neutral:

| Field | Meaning |
|---|---|
| `system` | System prompt |
| `messages` | `[LLMMessage]` (user or assistant text, plus optional images) |
| `maxTokens` | Output limit |
| `effort` | `low`, `medium` or `high` |
| `minimalLatency` | Turn reasoning off where the model allows it (classification, instant line) |
| `usage` | Set by `LLMClient.stream`; providers fill it with tokens and the stop reason |

## Providers

| Provider | Endpoint | Mapping |
|---|---|---|
| `AnthropicProvider` | `POST /v1/messages` (`anthropic-version: 2026-10-21`) | The system prompt is sent as a cached block (`cache_control: ephemeral`), since profile and documents are stable within a session. `output_config.effort` comes from `effort`. Haiku with `minimalLatency` gets `thinking: disabled`. Opus 5/5.5, Sonnet 5.5 and Fable models send `fallbacks: "default"` with the `server-side-fallback-2026-07-01` beta, so a safety decline is retried on a fallback model. A `refusal` stop reason raises `LLMError.refused`. |
| `OpenAIProvider` | `POST /v1/chat/completions` | System as the first message, images as data URLs, `max_completion_tokens`, `reasoning_effort` for reasoning models (`minimal` when `minimalLatency`), `stream_options.include_usage`. |
| `OpenAIProvider` with a `Flavor` | xAI (`api.x.ai/v1`), Mistral (`api.mistral.ai/v1`), DeepSeek (`api.deepseek.com/v1`), OpenRouter (`openrouter.ai/api/v1`), Ollama (`<url>/v1`, no key) | The same chat API; each flavor sets the base URL, `max_tokens` (instead of `max_completion_tokens`), and whether `stream_options` usage reporting is sent (xAI, DeepSeek). No `reasoning_effort` outside OpenAI. For Anthropic/Claude models routed through OpenRouter (`Flavor.sendsOpenRouterCacheControl`), the system prompt is sent as a cached content block (`cache_control: ephemeral`, matching `AnthropicProvider`), and `OpenAIProvider.parse` extracts both `cached_tokens` and `cache_write_tokens` from `prompt_tokens_details` (both are subtracted from `prompt_tokens` in `PriceBook.cost` when falling back to list prices). OpenRouter takes a `reasoning` object instead (`Flavor.sendsOpenRouterReasoning`, `OpenAIProvider.openRouterReasoning`): with `minimalLatency`, both Claude Haiku (`claude-haiku`) and DeepSeek V4.1 Flash (`deepseek-v4.1-flash`) get `{"enabled": false}`, as `AnthropicProvider` disables Haiku's thinking. Without it, in an eval's 1,690 detection calls Haiku wrote a median of 271 output tokens (mean 292) for a reply of about 50; 58 calls reached the 600-token cap and 19 came back with no reply (`JSONExtract.decode` reports such a reply as empty). On non-`minimalLatency` calls, verified Anthropic and DeepSeek models (`claude-haiku`, `claude-sonnet`, `claude-opus`, `deepseek-v4.1-flash`) receive `{"effort": request.effort.rawValue}` so `low`/`medium` effort caps reasoning latency instead of using unbounded default thinking. Unverified models through OpenRouter (Gemini, OpenAI's) keep their default. Calls with a small budget that aren't latency-bound (`AnswerJudge`, the mock interviewer) could run into the same cap on a reasoning model; watch for output tokens at the cap in `usage.jsonl` or the trace. |
| `GeminiProvider` | `models/<model>:streamGenerateContent?alt=sse` | `systemInstruction`, inline images, `maxOutputTokens`, `thinkingBudget: 0` when `minimalLatency`. Thought parts are skipped, and a `SAFETY` finish raises `refused`. |

Each provider has a static `parse(_ payload:, usage:)` that turns one SSE `data:` payload into visible text, records usage, and throws on error events. These are unit-tested with recorded payloads (`LLMParsingTests`). `listModels()` backs the model pickers in Settings.

Keys come from `secrets.json` in the data folder (`Secrets.get(.anthropic)` and so on). A missing key raises `LLMError.missingKey`, which tells you where to add one.

**Fallback when a role's provider has no key** (Settings → Models → *Use another provider when a key is missing*, `AppSettings.useOtherProviders`, on by default). `LLMService.model(role)` returns the *effective* model (`ModelFallback.effective`): the configured one if its provider has a key; else the same model through OpenRouter if that key exists (`claude-sonnet-5-5` → `anthropic/claude-sonnet-5.5`, `gpt-5` → `openai/gpt-5`…); else the role's default model on the first other provider with a key (`ProviderID.defaultModel(for:)`; none for DeepSeek's vision). Ollama is never substituted. Traces record the model actually called. At session start, `AppState.modelKeyWarning` puts a warning (substitute in use) or an error (no key works) in the "Listening" notice.

## The client and tracing

`LLMClient` is the protocol every caller uses:

```swift
protocol LLMClient: Sendable {
    func model(_ role: ModelRole) -> ModelRef
    func rawStream(_ role: ModelRole, _ request: LLMRequest) -> AsyncThrowingStream<String, Error>
}
```

The protocol extension provides `stream(_:_:purpose:answerID:)`, `complete` and `completeJSON`. **Always call these, never `rawStream`**, because they record the call in the current session trace:

| Event | Contents |
|---|---|
| `llm.call` | Purpose, role, provider, model, system prompt and messages (as blobs), image count, max tokens, effort |
| `llm.first` | Time to first token |
| `llm.done` | Total time, characters, input, output and cache tokens, stop reason, served model, optional exact `cost` and `generationID` (e.g. OpenRouter), response (blob) |
| `llm.error` / `llm.cancelled` | Same, with the error; cancelled OpenRouter streams follow up with `llm.cost` via `GET /api/v1/generation` when a `generationID` arrived before cancellation |

When an OpenRouter key is configured, `OpenRouterBilling` (`Sources/iView/Cost/OpenRouterBilling.swift`) also reads key spend and remaining limit from `GET /api/v1/key` for Settings → AI Providers, the live overlay cost tooltip, and History totals.

`LLMPurpose` labels why a call was made, so latency and cost can be broken down:

- `instant`, `full`, `refine`, `update` (an early answer rewritten for the finished question), `verify`, `detect`;
- `report`, `qa`, `prep`, `mock`, `ask`, `judge`;
- `other`.

`completeJSON` extracts the first balanced `{…}` or `[…]` from the reply (`JSONExtract`, which tolerates code fences and prose) and decodes it.

## Implementations

- **`LLMService`:** real providers, configured from `AppSettings`. `LLMService.client(settings:)` returns it, or `FakeLLM` when `IVIEW_FAKE_LLM=1`.
- **`FakeLLM`:** scripted and key-free, with a per-word stream delay. Its default responder:
  - returns detection JSON (answering when the last interviewer line looks like a question);
  - returns "OK" for verification and an instant line for instant prompts;
  - returns valid JSON for the judge and QA;
  - returns a canned answer with `⟦invented⟧` markers for everything else.

  Pass a custom `responder` in tests.
- **`AppState.llmOverride`:** lets tests inject any client into the running app state.

## Errors

`LLMError` covers:

- `missingKey`;
- `http(status, body)`, where the body is shown truncated;
- `refused(category)`;
- `badResponse`.

Failures in a full answer show on the answer card and are traced as `answer.failed`. A failed instant line is logged and ignored.
