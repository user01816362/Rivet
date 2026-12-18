# AI chat · Interaction, rendering and API contract

Reviewed 18 December 2026. This document applies to Vela's contextual assistant and Rivet's project chat. Each app implements its own authorization rules and storage. Sharing this design does not create a runtime dependency or permission to share customer data.

## Trace of the local LiveContainer implementation

All paths below are relative to projects/LiveContainer/LiveContainerSwiftUI. These findings describe the local snapshot. Source review alone cannot establish frame rate, live provider acceptance or visual quality.

| Source | What exists | Decision |
| --- | --- | --- |
| Views/Studio/LCAgentChatView.swift:295–520,903–1058 | Voice draft handling, media preparation and model/provider switching | Preserve existing text during dictation. Show editable transcription and upload preview. Never auto-send speech. |
| Same file:1330–1521,1818–1921 | Lazy transcript, separate live section, scroll phase and proximity tracking with a 48-point threshold | Follow only while reading the end. Scrolling up stops following. A New Reply control jumps to the end. Test the threshold with the keyboard and large text. |
| Same file:792–845,2318–2378,2484–2509 | Usage detail, edit and resend, estimated versus known context counts | Separate active context, per-turn usage and total conversation usage. Editing an earlier message creates a branch. Never replay an approved operation automatically. |
| Views/Studio/LCAgentComponents.swift:372–709,935–1142 | Eight block kinds, horizontal code and table surfaces, inline AttributedString parsing and plain-text fallback. Parsing is called in the view body at line 1061. | Preserve readable partial output. Profile repeated parsing under long streams. Cache completed blocks by message revision and render only the changing tail. |
| Same file:1388–1480,1801–1879,2150–2246 | Live edit preview, diffs, expandable tool calls, thinking presentation and structured questions | Rivet gets file diffs. Vela gets signing-plan changes. Show operation status and a provider-supported public summary only. Never request or expose private chain-of-thought. |
| Utilities/Agent/LCAgentSessionManager.swift:1414–1478,1645–1668,1794–1814 | Builds a transmission copy, targets 78% of estimated available tokens, initially protects six recent messages, reduces older tool content and groups turns. Estimates mainly by characters divided by four. Apple on-device route sends no tool definitions at this call site. | Preserve original history. Budget Arabic, attachments and tools explicitly. A two-group conversation can exit over budget. Recheck final payload. Do not claim every provider can call tools. |
| Utilities/Agent/LCAgentModels.swift:115–168,343–355,507–788 and LCAgentStreaming.swift:1967–1986,2277–2284,2898,3504–3526 | Twelve provider choices, fallback model limits, effort mappings and protocol branches. High and Max both map to high in the OpenAI and Gemini helpers. One Gemini budget branch uses automatic or zero. | Show only distinct verified effective options. Treat model limits as dated data. Never infer actual effort from the label alone. |

## Two conversations with different permissions

**Vela.** The header says “Ask about Reader” with version, active job and a removable context chip. First answer in plain language, then Evidence and one relevant action. If no cloud account exists, the user still gets the same deterministic diagnostics. Example when verified by the queue

    Reader needs a device slot. Sketch has reserved the last one.
    Removing Sketch from the queue keeps its downloaded file.
    [Review queue]    [How slots work]

The button navigates to the real queue. No mutation comes from the text itself. When the reservation changes, mark old advice outdated and refresh the proposed action. Never expose a terminal, code patcher or arbitrary file access through Vela's assistant.

**Rivet.** The header shows project, branch or checkpoint and execution location. Let users attach selected files, result ranges and build diagnostics. Render changed files, before/after diffs, tests and local evidence links. A long run can collapse into Activity and reopen at the same step. Stop generation and Stop job are different commands. State which work continues. Project tooling remains scoped to the existing task authorization.

**Both.** Use selectable assistant text, a quiet user bubble and a multiline composer. Keep Send, Stop and attachment controls reachable with large text. Preserve drafts per conversation. Keep model choice, usage, effort and privacy in one expandable menu. Show execution location before sending. Never silently move a local conversation to a remote provider. Provide search, rename, export redacted transcript, delete and start fresh. Deleting a thread never removes an app, project or backup. Explain remote retention separately.

## Markdown that survives streaming

Use [SwiftUI Text](https://developer.apple.com/documentation/swiftui/text) for inline styling and separate block views for structure. Define a documented [GitHub Flavored Markdown](https://github.github.com/gfm/) subset. Do not claim complete CommonMark or GFM support until a conformance suite passes.

- Headings use semantic heading traits and scalable styles. Support paragraphs, emphasis, strong text, inline code, links, numbered and bulleted lists, quotes, dividers, fenced code and tables. Preserve original numbering and cap visual indentation so narrow screens retain readable text.
- Retain the exact source string. Assemble complete Unicode text before parsing. Coalesce deltas instead of inserting one message per token. Keep stable block identity as a partial line becomes a table header or a fence closes. A provisional structure can revise the preceding line. The final parsed result must match a single parse of the original source.
- Keep unfinished code visible and verbatim. Highlight completed code off the main thread, keyed by language, appearance and text revision. Cancel stale highlights. Offer Copy Code, Wrap and Expand. Plain text is the fallback for unsupported syntax, parse errors or size limits. Never execute a fenced block as an action.
- Tables scroll within the block. At accessibility sizes offer stacked rows with repeated column labels. Preserve escaped pipes and pipes in inline code. Accessible cells announce row and column headings. Keep technical tokens left-to-right in Arabic text. Copy Markdown and Copy Plain Text must have distinct previews.
- Render raw HTML as inert text. Do not auto-fetch remote images or execute embedded links. Show external host names before leaving the app. Only trusted application records can create local navigation controls. A model-generated action-shaped link never authorizes a tool.
- Use the local appwright/host/EditRunKit/Tests/EditRunKitTests/Agent/AgentMarkdownTests.swift:5–50 as fixture inspiration for nested lists, unclosed fences, quotes and hashes. Add mixed Arabic and English, emoji split across network frames, long URLs, malformed tables, code with Markdown punctuation and a theme change during syntax highlighting.

## Context management

Keep three independent stores. The transcript preserves what the person saw. The task journal holds verified facts, permissions and receipts. The outgoing model context is a temporary filtered view. A summary is never an authority for an action.

1. Resolve the active model and deployment limits. Budget system and developer instructions, tool schemas, history, attachments, expected tool results, output allowance and any provider-specific reasoning accounting. Avoid double counting tokens included in an output limit. Label approximate figures “Estimated”. A missing limit is unknown.
2. Remove stale duplicate diagnostics and substitute references for long logs. Preserve the current goal, corrections, explicit constraints, unresolved questions, latest verified state, evidence IDs and outstanding tool pairs. Retrieve only relevant excerpts. Keep required protocol items intact.
3. If still too large, compact complete older turns using a supported provider mechanism or a local factual handoff. Keep tool calls and results together. Never edit an opaque provider item. Offer “View retained context” showing a readable list of retained facts, omitted ranges and retrieval links. Keep the full local transcript available.
4. Recheck the serialized request, including very short conversations with huge attachments. If too large, offer a smaller selection or a new branch. On overflow retry at most once with a smaller context before asking for input. Never retry a side effect during compaction.
5. Changing providers creates a fresh request with approved portable facts only. Reconfirm uploads, discard incompatible continuation state and invalidate pending authorizations. Switching accounts cannot reveal the previous account's chat or attachments.

## Model and API compatibility

For each supported deployment record provider, endpoint, exact model, region if applicable, API version, supported inputs, streaming protocol, output types, tools, context limits, reasoning options, compaction support, retention policy and last verified date. Default to **Auto** when omission is supported. Explain that higher effort may increase latency and cost. Never label a choice Max if it sends the same setting as High. Hide unsupported options, and show the effective setting after fallback. Changing effort affects the next request only.

| Route | Protocol decision and primary reference |
| --- | --- |
| Apple on-device | Check [SystemLanguageModel availability](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel) before offering a session. Verify language and device support. Always retain deterministic help. |
| OpenAI | Follow [reasoning](https://developers.openai.com/api/docs/guides/reasoning) and [compaction](https://developers.openai.com/api/docs/guides/compaction). Distinguish Responses effort configuration from Chat Completions. Preserve required continuation items. Only offer native compaction when the selected route supports it. |
| Azure OpenAI | Verify the deployed model and [Azure reasoning guidance](https://learn.microsoft.com/en-us/azure/ai-services/openai/how-to/reasoning). Never infer deployment capabilities from an alias. |
| Anthropic | Check [effort](https://platform.claude.com/docs/en/build-with-claude/effort) independently from thinking configuration. Do not send a legacy token budget to a model that requires another mechanism. |
| Gemini | Check [thinking controls](https://ai.google.dev/gemini-api/docs/thinking) and [thought signatures](https://ai.google.dev/gemini-api/docs/thought-signatures). Use the supported level or budget for that model. Preserve required opaque parts in their original order without displaying them. |
| AWS Bedrock | Validate [ConverseStream](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_ConverseStream.html) or the actual native route separately. Test model, region, event decoding and tool completion. |
| Other reference adapters | Test [xAI](https://docs.x.ai/developers/model-capabilities/text/reasoning), [Groq](https://console.groq.com/docs/reasoning), [Mistral](https://docs.mistral.ai/capabilities/reasoning), [DeepSeek](https://api-docs.deepseek.com/guides/thinking_mode) and [OpenRouter](https://openrouter.ai/docs/guides/best-practices/reasoning-tokens) individually before enabling each. A custom endpoint starts with only the features its owner has demonstrated. Never forward credentials to a different host. |

The table records routes to evaluate. None has passed integration testing in either new app. For Vela start with offline explanations and one validated opt-in provider. Rivet may expose additional adapters after their fixtures pass. Review [Apple's generative AI guidance](https://developer.apple.com/design/human-interface-guidelines/generative-ai) for disclosure and control.

## Streaming, tools and acceptance tests

Parse protocol events before rendering. Retain message ID, content index, call ID and matched result. A partial JSON argument is a preview only. Validate final typed arguments, permissions and current state before enabling an action. A connection drop is an interrupted response. Preserve partial content and show Retry or Continue where actually available. Do not mark success on end-of-file alone. Never switch providers after partial output without explicit approval.

| Fixture | Required result |
| --- | --- |
| Split Markdown at every byte boundary in short fixtures | Same final blocks, plain text and verbatim code as one-shot input. No duplicate rows. |
| Thousands of lines plus a long live reply | Measure scroll responsiveness, memory and parsing cost. Reading older messages stays anchored during keyboard and window changes. |
| Arabic thread, large screenshot and two oversized turns | Honest usage estimate, retained task constraints, no orphan tool result, no infinite overflow loop. |
| Repeated tool event, disconnect after approval, late completion after Stop | A single durable receipt. Reconcile before offering retry. Ignore late UI changes from obsolete requests. |
| Unsupported effort, quota error, local model unavailable, provider change | No invented setting, silent cloud fallback or discarded draft. Show a specific next step. |
| Light to dark mid-reply, Increased Contrast, Reduce Motion, VoiceOver | Text, links, chips, tables, selection, code, diffs and tool cards stay legible. Reading focus survives. Announce completion once, never every token. |

Record screenshots, timing, memory, provider fixtures and redacted outcomes on physical iPhone and iPad. All results remain pending.
