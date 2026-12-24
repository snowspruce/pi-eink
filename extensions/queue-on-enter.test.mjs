/**
 * Tests for the queue-on-enter extension: Enter while the agent is streaming
 * (streamingBehavior "steer") is re-queued as a followUp instead of cutting into
 * the current run.
 */
import { describe, it } from "node:test";
import assert from "node:assert/strict";
import mod from "./queue-on-enter.ts";

async function setup() {
	const sent = [];
	let inputHandler = null;
	const pi = {
		on: (name, fn) => {
			if (name === "input") inputHandler = fn;
		},
		sendUserMessage: async (content, options) => {
			sent.push({ content, options });
		},
	};
	await mod(pi);
	return { inputHandler, sent };
}

describe("queue-on-enter", () => {
	it("requeues an interactive steer input as a followUp", async () => {
		const { inputHandler, sent } = await setup();
		const res = await inputHandler({
			source: "interactive", streamingBehavior: "steer", text: "task A", images: [],
		});
		assert.equal(res.action, "handled");
		assert.equal(sent.length, 1);
		assert.equal(sent[0].content, "task A");
		assert.deepEqual(sent[0].options, { deliverAs: "followUp", expandPromptTemplates: true });
	});

	it("leaves idle input, followUp input and extension messages alone", async () => {
		const { inputHandler, sent } = await setup();
		assert.equal((await inputHandler({ source: "interactive", text: "idle", images: [] })).action, "continue");
		assert.equal((await inputHandler({
			source: "interactive", streamingBehavior: "followUp", text: "alt-enter", images: [],
		})).action, "continue");
		assert.equal((await inputHandler({
			source: "extension", streamingBehavior: "followUp", text: "from ext", images: [],
		})).action, "continue");
		assert.equal(sent.length, 0);
	});

	it("falls back to continue when queueing throws", async () => {
		let inputHandler = null;
		await mod({
			on: (name, fn) => { if (name === "input") inputHandler = fn; },
			sendUserMessage: async () => { throw new Error("rejected"); },
		});
		const res = await inputHandler({
			source: "interactive", streamingBehavior: "steer", text: "task", images: [],
		});
		assert.equal(res.action, "continue");
	});

	it("keeps attached images and handles image-only input", async () => {
		const { inputHandler, sent } = await setup();
		const img = { type: "image", data: "AA==", mimeType: "image/png" };
		let res = await inputHandler({
			source: "interactive", streamingBehavior: "steer", text: "look", images: [img],
		});
		assert.equal(res.action, "handled");
		assert.deepEqual(sent[0].content, [{ type: "text", text: "look" }, img]);
		res = await inputHandler({ source: "interactive", streamingBehavior: "steer", text: "", images: [img] });
		assert.equal(res.action, "handled");
		assert.deepEqual(sent[1].content, [img]);
	});
});
