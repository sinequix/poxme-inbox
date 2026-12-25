// Copyright (c) 2026 Sinequix
// Licensed under the Apache 2.0 license found in the LICENSE file or at:
//     https://opensource.org/licenses/Apache-2.0

/**
 * Inbox LLM routing switch.
 *
 * Workers AI is disabled so poxme-inbox stops consuming neurons on the
 * sinequix account. Mail delivery, storage, drafts, and send keep working.
 *
 * The replacement router should plug in here: set enabled/provider, return a
 * chat model from resolveInboxChatModel(), and restore injection/verify calls
 * through that router instead of env.AI.
 */

import type { Env } from "../types";
import { getAiModels } from "./ai-config";

export const INBOX_LLM_ROUTER = {
	enabled: false,
	provider: null as string | null,
} as const;

export const INBOX_LLM_UNAVAILABLE_MESSAGE =
	"Inbox AI is paused. Workers AI is disabled while a replacement LLM router is prepared. Mail is still stored, and drafts can be written and sent without model verification.";

export function isInboxLlmEnabled(_env?: Env): boolean {
	return INBOX_LLM_ROUTER.enabled;
}

export function resolveInboxChatModel(env: Env) {
	const models = getAiModels(env);
	if (!INBOX_LLM_ROUTER.enabled) {
		return {
			ok: false as const,
			modelId: models.chat,
			message: INBOX_LLM_UNAVAILABLE_MESSAGE,
		};
	}
	return {
		ok: true as const,
		modelId: models.chat,
		message: null,
	};
}
