/**
 * Enter 在 agent 运行中按「排队」处理（followUp），而不是插队（steer）。
 *
 * pi 1.11 的 TUI：运行中按 Enter 发送的是 streamingBehavior "steer"（当前 assistant
 * 回合结束后立刻插进下一轮，会打断多步任务），只有 Alt+Enter 才是 "followUp"
 * （等当前任务完全结束再执行）。连续输入多个任务时，Enter 会把它们逐个插进当前
 * 任务中间，而不是按输入顺序排在后面。
 *
 * 这里用公开的 input 事件把「交互式输入 + streamingBehavior === "steer"」重新投递为
 * followUp：input 事件在内置/扩展斜杠命令处理之后、模板展开之前触发；返回 handled
 * 阻止原来的 steer 路径，再用 pi.sendUserMessage(..., { deliverAs: "followUp",
 * expandPromptTemplates: true }) 把同一段文本/图片排到 followUp 队列尾部（FIFO，
 * followUpMode one-at-a-time 时一条做完再做下一条）。空闲输入、扩展发出的消息、
 * 已经是 followUp 的输入都不动；Alt+Enter 仍然照旧。
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export default function (pi: ExtensionAPI) {
	pi.on("input", async (event) => {
		if (event.source !== "interactive") return { action: "continue" };
		if (event.streamingBehavior !== "steer") return { action: "continue" };
		const text = String(event.text ?? "");
		const images = Array.isArray(event.images) ? event.images : [];
		if (!text.trim() && images.length === 0) return { action: "continue" };
		const parts: Array<Record<string, unknown>> = [];
		if (text) parts.push({ type: "text", text });
		for (const img of images) parts.push(img as Record<string, unknown>);
		const content = parts.length === 1 && parts[0].type === "text" ? text : parts;
		try {
			await pi.sendUserMessage(content as never, {
				deliverAs: "followUp",
				expandPromptTemplates: true,
			} as never);
		} catch {
			// let pi's normal steer path handle it rather than turning a queueing failure
			// into an extension error (the runner catches thrown handler errors anyway).
			return { action: "continue" };
		}
		return { action: "handled" };
	});
}
