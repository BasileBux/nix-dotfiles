/**
 * notify_phone — push notifications to the user's phone via self-hosted ntfy.
 *
 * Publishes to ntfy on genome (tailnet-only, no auth — same trust model as
 * everything else on the tailnet). The phone subscribes to the topic in the
 * ntfy app; publishing implicitly creates it server-side.
 *
 * Override via env: PI_NTFY_URL (default genome tailnet URL), PI_NTFY_TOPIC.
 */

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";

const DEFAULT_URL = "https://genome.tail7925e1.ts.net";
const DEFAULT_TOPIC = "pi";

const prioritySchema = Type.Optional(
	Type.Union([Type.Literal(1), Type.Literal(2), Type.Literal(3), Type.Literal(4), Type.Literal(5)], {
		description: "ntfy priority: 1=min, 3=default, 4=high, 5=urgent/attention-grabbing",
	}),
);

export default function (pi: ExtensionAPI) {
	const baseUrl = (process.env.PI_NTFY_URL ?? DEFAULT_URL).replace(/\/+$/, "");
	const topic = process.env.PI_NTFY_TOPIC ?? DEFAULT_TOPIC;

	pi.registerTool({
		name: "notify_phone",
		label: "Notify Phone",
		description:
			"Send a push notification to the user's phone through self-hosted ntfy. " +
			"Only call this when the user explicitly asks to be pinged/notified on their phone.",
		promptSnippet: "Send a push notification to the user's phone via ntfy",
		promptGuidelines: [
			"Use notify_phone ONLY when the user explicitly asks (e.g. \"ping my phone when done\", \"notify me\"); never as a spontaneous courtesy notification.",
			"When the user asks for a phone ping on task completion, call notify_phone once at the very end, after all other work (builds, checks, commits) has finished, with a short summary of the outcome.",
			"If notify_phone fails, do NOT retry: the user simply won't get a notification, and that's acceptable. Briefly mention the failure in your final reply and move on.",
		],
		parameters: Type.Object({
			message: Type.String({ description: "Notification body (plain text or markdown)" }),
			title: Type.Optional(Type.String({ description: "Short notification title" })),
			priority: prioritySchema,
			tags: Type.Optional(
				Type.Array(Type.String(), {
					description: "ntfy tags; emoji shortcodes like 'white_check_mark' render as emoji",
				}),
			),
		}),

		async execute(_toolCallId, params, signal) {
			const timeout = AbortSignal.timeout(15_000);
			const sig = signal ? AbortSignal.any([signal, timeout]) : timeout;

			const body: Record<string, unknown> = {
				topic,
				message: params.message,
			};
			if (params.title !== undefined) body.title = params.title;
			if (params.priority !== undefined) body.priority = params.priority;
			if (params.tags !== undefined && params.tags.length > 0) body.tags = params.tags;

			let res: Response;
			try {
				res = await fetch(`${baseUrl}/`, {
					method: "POST",
					headers: { "Content-Type": "application/json" },
					body: JSON.stringify(body),
					signal: sig,
				});
			} catch (err) {
				throw new Error(
					`Could not reach ntfy at ${baseUrl} (is the tailnet up?): ${err instanceof Error ? err.message : err}`,
				);
			}

			if (!res.ok) {
				const text = await res.text().catch(() => "");
				throw new Error(`ntfy returned ${res.status}: ${text.slice(0, 300)}`);
			}

			const json = (await res.json()) as { id?: string };
			return {
				content: [{ type: "text", text: `Notification sent to phone (topic "${topic}", id ${json.id ?? "?"}).` }],
				details: { id: json.id, topic },
			};
		},
	});
}
