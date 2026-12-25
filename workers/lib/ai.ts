// Copyright (c) 2026 Cloudflare, Inc.
// Licensed under the Apache 2.0 license found in the LICENSE file or at:
//     https://opensource.org/licenses/Apache-2.0

/**
 * Email security and quality helpers.
 *
 * Workers AI calls are disabled. isPromptInjection skips the remote scanner
 * and verifyDraft returns the original body so send/draft flows stay intact.
 * Reconnect these helpers to the replacement LLM router instead of env.AI.
 */

import { stripHtmlToText } from "./email-helpers";
import { isInboxLlmEnabled } from "./llm-router";

export async function isPromptInjection(
	bodyHtml: string | null | undefined,
	_model?: string,
): Promise<boolean> {
	if (!bodyHtml) return false;

	const plainText = stripHtmlToText(bodyHtml).trim();
	if (plainText.length < 10) return false;

	if (!isInboxLlmEnabled()) {
		// Auto-draft is skipped separately while the router is offline.
		return false;
	}

	// Replacement router hook: run the injection classifier here.
	return false;
}

export async function verifyDraft(
	body: string,
	_model?: string,
): Promise<string> {
	if (!body || !body.trim()) return body;
	if (!isInboxLlmEnabled()) return body;

	// Replacement router hook: proofread the draft through the new model.
	return body;
}
