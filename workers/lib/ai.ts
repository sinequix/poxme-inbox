// Copyright (c) 2026 Cloudflare, Inc.
// Licensed under the Apache 2.0 license found in the LICENSE file or at:
//     https://opensource.org/licenses/Apache-2.0

/**
 * Email security and quality helpers.
 *
 * Workers AI calls are disabled. While the replacement router is offline,
 * isPromptInjection skips the remote scanner and verifyDraft returns the
 * original body so send/draft flows stay intact. If the router flag is turned
 * on before those helpers are implemented, they fail closed instead of
 * silently skipping verification.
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

	// Fail closed until the replacement router implements the classifier.
	return true;
}

export async function verifyDraft(
	body: string,
	_model?: string,
): Promise<string> {
	if (!body || !body.trim()) return body;
	if (!isInboxLlmEnabled()) return body;

	throw new Error("Inbox LLM router is enabled but draft verification is not implemented.");
}
