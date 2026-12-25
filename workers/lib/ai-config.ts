// Copyright (c) 2026 Sinequix
// Licensed under the Apache 2.0 license found in the LICENSE file or at:
//     https://opensource.org/licenses/Apache-2.0

// Model IDs reserved for the replacement inbox LLM router.
// Workers AI is disabled; these values are not sent to Cloudflare inference.
//
// Override by setting AI_MODEL_CHAT / AI_MODEL_INJECTION / AI_MODEL_VERIFY in
// wrangler.jsonc `vars` (or as secrets) once the new router is connected.

import type { Env } from "../types";

export interface AiModels {
	/** General chat + auto-draft agent model. */
	chat: string;
	/** Small, fast instruct model for the yes/no prompt-injection classifier. */
	injection: string;
	/** Capable instruct model for proofreading/verifying outgoing drafts. */
	verify: string;
}

const DEFAULT_CHAT = "openai/gpt-5-mini";
const DEFAULT_INJECTION = "openai/gpt-5-mini";
const DEFAULT_VERIFY = "openai/gpt-5-mini";

export function getAiModels(env: Env): AiModels {
	return {
		chat: env.AI_MODEL_CHAT || DEFAULT_CHAT,
		injection: env.AI_MODEL_INJECTION || DEFAULT_INJECTION,
		verify: env.AI_MODEL_VERIFY || DEFAULT_VERIFY,
	};
}
