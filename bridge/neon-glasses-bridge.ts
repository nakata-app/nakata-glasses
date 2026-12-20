#!/usr/bin/env bun
// Nakata Glasses — OAuth Gemini 4 Neon Vision Bridge (Mac mini / Tailscale)
//
// Exposes an OpenAI-compatible HTTP endpoint (/health, /v1/models, /v1/chat/completions)
// backed by the local signed-in Antigravity (`agy`) Google AI Pro OAuth session.
// Supports both spoken text queries and Ray-Ban Meta Gen 3 camera frames (base64 data URLs).
//
// Usage:
//   NEON_BRIDGE_PORT=8788 NEON_BRIDGE_TOKEN=optional-secret bun run bridge/neon-glasses-bridge.ts

import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";

const PORT = Number.parseInt(process.env.NEON_BRIDGE_PORT ?? "8788", 10);
const HOST = process.env.NEON_BRIDGE_HOST ?? "0.0.0.0";
const REQUIRED_TOKEN = (process.env.NEON_BRIDGE_TOKEN ?? "").trim();
const AGY_BIN = process.env.AGY_BIN ?? `${process.env.HOME ?? "/Users/macmini"}/.local/bin/agy`;
const FRAME_DIR = join(tmpdir(), "nakata-glasses-frames");

mkdirSync(FRAME_DIR, { recursive: true, mode: 0o700 });

export const SUPPORTED_NEON_MODELS = [
	{ id: "gemini-4-neon-low", label: "Gemini 4 Neon (Low · Fast Glasses Default)" },
	{ id: "gemini-4-neon-medium", label: "Gemini 4 Neon (Medium · Balanced)" },
	{ id: "gemini-4-neon-high", label: "Gemini 4 Neon (High · Deep Reasoning)" },
	{ id: "gemini-4-carbon-medium", label: "Gemini 4 Carbon (Medium)" },
	{ id: "gemini-4-carbon-high", label: "Gemini 4 Carbon (High)" },
	{ id: "gemini-helium-low", label: "Gemini Helium (Fast)" },
	{ id: "gemini-4-hydrogen-low", label: "Gemini 4 Hydrogen (Low)" },
	{ id: "gemini-4-hydrogen-medium", label: "Gemini 4 Hydrogen (Medium)" },
] as const;

const ALLOWED_MODELS = new Set<string>(SUPPORTED_NEON_MODELS.map((m) => m.id));

export function normalizeNeonModel(requested?: string): string {
	const raw = (requested ?? "").trim().toLowerCase();
	if (!raw || raw === "neon" || raw === "neon-low" || raw === "gemini-4-neon") {
		return "gemini-4-neon-low";
	}
	if (raw === "neon-medium") return "gemini-4-neon-medium";
	if (raw === "neon-high") return "gemini-4-neon-high";
	if (raw === "carbon") return "gemini-4-carbon-medium";
	if (raw === "helium" || raw === "gemini-helium") return "gemini-helium-low";
	if (raw === "hydrogen") return "gemini-4-hydrogen-low";
	if (ALLOWED_MODELS.has(raw)) return raw;
	return "gemini-4-neon-low";
}

interface ChatMessage {
	role?: string;
	content?: unknown;
}

export function extractPromptAndImages(messages: ChatMessage[]): {
	prompt: string;
	images: Array<{ ext: string; bytes: Buffer }>;
} {
	const systemParts: string[] = [];
	const historyLines: string[] = [];
	const images: Array<{ ext: string; bytes: Buffer }> = [];

	for (const msg of messages) {
		const role = (msg.role ?? "user").toLowerCase();
		if (typeof msg.content === "string") {
			if (role === "system") systemParts.push(msg.content.trim());
			else historyLines.push(`${role === "assistant" ? "Assistant" : "User"}: ${msg.content.trim()}`);
			continue;
		}
		if (Array.isArray(msg.content)) {
			const textChunks: string[] = [];
			for (const part of msg.content) {
				if (!part || typeof part !== "object") continue;
				const p = part as Record<string, unknown>;
				if (p.type === "text" && typeof p.text === "string") {
					textChunks.push(p.text.trim());
				} else if (p.type === "image_url" && p.image_url && typeof p.image_url === "object") {
					const url = String((p.image_url as Record<string, unknown>).url ?? "");
					const match = /^data:image\/(jpeg|jpg|png|webp);base64,(.+)$/i.exec(url);
					if (match) {
						const ext = match[1]!.toLowerCase() === "jpeg" ? "jpg" : match[1]!.toLowerCase();
						images.push({ ext, bytes: Buffer.from(match[2]!, "base64") });
					}
				}
			}
			const joined = textChunks.filter(Boolean).join(" ");
			if (joined) {
				historyLines.push(`${role === "assistant" ? "Assistant" : "User"}: ${joined}`);
			}
		}
	}

	const header =
		systemParts.join("\n\n") ||
		"You are Nakata speaking through Ray-Ban Meta Gen 3 smart glasses. Reply concisely in 1-3 short spoken sentences in the same language as the user (default Turkish if ambiguous), with no markdown formatting chrome.";
	const transcript = historyLines.slice(-10).join("\n");
	return {
		prompt: `${header}\n\nConversation:\n${transcript}\n\nReply directly with only the spoken answer:`,
		images,
	};
}

async function runAgyPrompt(model: string, prompt: string, imagePaths: string[]): Promise<string> {
	const args: string[] = [
		"--disable-slash-commands",
		"--dangerously-skip-permissions",
		"--model",
		model,
	];
	let fullPrompt = prompt;
	if (imagePaths.length > 0) {
		args.push("--add-dir", FRAME_DIR);
		const pathList = imagePaths.join(", ");
		fullPrompt =
			`First inspect the attached smart-glasses camera frame(s) at ${pathList} using read_file, then answer the user's question concisely for spoken audio output.\n\n` +
			prompt;
	}
	args.push("-p", fullPrompt);

	return new Promise<string>((resolve, reject) => {
		const child = spawn(AGY_BIN, args, {
			cwd: FRAME_DIR,
			env: { ...process.env, AGY_AUTO_COMPACT: "0" },
			stdio: ["ignore", "pipe", "pipe"],
		});
		let stdout = "";
		let stderr = "";
		const timer = setTimeout(() => {
			child.kill("SIGTERM");
			reject(new Error("agy OAuth Neon request timed out after 90s"));
		}, 90_000);

		child.stdout.setEncoding("utf8");
		child.stdout.on("data", (chunk: string) => {
			stdout += chunk;
		});
		child.stderr.setEncoding("utf8");
		child.stderr.on("data", (chunk: string) => {
			stderr += chunk;
		});
		child.on("error", (err) => {
			clearTimeout(timer);
			reject(err);
		});
		child.on("close", (code) => {
			clearTimeout(timer);
			const cleaned = stdout.trim();
			if (code !== 0 && !cleaned) {
				reject(new Error(stderr.trim() || `agy exited with code ${code}`));
				return;
			}
			resolve(cleaned);
		});
	});
}

function jsonResponse(body: unknown, status = 200): Response {
	return new Response(JSON.stringify(body), {
		status,
		headers: {
			"content-type": "application/json; charset=utf-8",
			"access-control-allow-origin": "*",
			"access-control-allow-headers": "authorization, content-type",
			"access-control-allow-methods": "GET, POST, OPTIONS",
		},
	});
}

function isAuthorized(req: Request): boolean {
	if (!REQUIRED_TOKEN) return true;
	const auth = req.headers.get("authorization") ?? "";
	const bearer = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
	return bearer === REQUIRED_TOKEN;
}

function readLocalOpenAIKey(): string {
	const envKey = (process.env.GLASSES_OPENAI_API_KEY ?? "").trim();
	if (envKey.startsWith("sk-")) return envKey;
	const secretPath = join(homedir(), ".nakata", "openai-glasses.env");
	if (!existsSync(secretPath)) return "";
	try {
		const raw = readFileSync(secretPath, "utf8");
		const match = /^OPENAI_API_KEY=(.+)$/m.exec(raw);
		return (match?.[1] ?? "").trim().replace(/^['"]|['"]$/g, "");
	} catch {
		return "";
	}
}

export function isPrivateOrTailscaleIP(rawAddr?: string | null): boolean {
	if (!rawAddr) return false;
	const ip = rawAddr.startsWith("::ffff:") ? rawAddr.slice(7) : rawAddr;
	if (ip === "127.0.0.1" || ip === "::1") return true;
	const parts = ip.split(".").map((n) => Number.parseInt(n, 10));
	if (parts.length !== 4 || parts.some((n) => Number.isNaN(n) || n < 0 || n > 255)) return false;
	const [a, b] = parts as [number, number, number, number];
	if (a === 10) return true;
	if (a === 192 && b === 168) return true;
	if (a === 172 && b >= 16 && b <= 31) return true;
	if (a === 100 && b >= 64 && b <= 127) return true; // Tailscale CGNAT
	return false;
}

if (import.meta.main) {
	Bun.serve({
		hostname: HOST,
		port: PORT,
		maxRequestBodySize: 25 * 1024 * 1024,
		async fetch(req: Request, server): Promise<Response> {
			const url = new URL(req.url);
			if (req.method === "OPTIONS") return jsonResponse({ ok: true });
			if (req.method === "GET" && url.pathname === "/health") {
				return jsonResponse({
					ok: true,
					service: "nakata-neon-glasses-bridge",
					defaultModel: "gemini-4-neon-low",
					hasOpenAIBootstrap: Boolean(readLocalOpenAIKey()),
					models: SUPPORTED_NEON_MODELS.map((m) => m.id),
				});
			}
			if (!isAuthorized(req)) {
				return jsonResponse({ error: { message: "Unauthorized" } }, 401);
			}
			if (req.method === "GET" && url.pathname === "/openai/bootstrap") {
				if (req.headers.get("x-forwarded-for") || req.headers.get("cf-connecting-ip")) {
					return jsonResponse({ error: { message: "Direct LAN/Tailscale connection required" } }, 403);
				}
				const clientIP = server.requestIP(req)?.address ?? "";
				if (!isPrivateOrTailscaleIP(clientIP)) {
					return jsonResponse({ error: { message: "Forbidden outside LAN/Tailscale" } }, 403);
				}
				const apiKey = readLocalOpenAIKey();
				if (!apiKey) {
					return jsonResponse({ error: { message: "No local OpenAI key in ~/.nakata/openai-glasses.env" } }, 404);
				}
				return jsonResponse({
					ok: true,
					apiKey,
					realtimeModel: "gpt-realtime-2.1-mini",
					chatModel: "gpt-6.3-astra",
					voice: "marin",
				});
			}
			if (req.method === "GET" && url.pathname === "/v1/models") {
				return jsonResponse({
					object: "list",
					data: SUPPORTED_NEON_MODELS.map((m) => ({
						id: m.id,
						object: "model",
						owned_by: "google-antigravity-oauth",
						description: m.label,
					})),
				});
			}
			if (req.method === "POST" && url.pathname === "/v1/chat/completions") {
				const writtenFiles: string[] = [];
				try {
					const body = (await req.json()) as {
						model?: string;
						messages?: ChatMessage[];
					};
					const model = normalizeNeonModel(body.model);
					const { prompt, images } = extractPromptAndImages(body.messages ?? []);
					for (const img of images) {
						const filePath = join(FRAME_DIR, `frame-${randomUUID()}.${img.ext}`);
						writeFileSync(filePath, img.bytes, { mode: 0o600 });
						writtenFiles.push(filePath);
					}
					const reply = await runAgyPrompt(model, prompt, writtenFiles);
					return jsonResponse({
						id: `chatcmpl-${randomUUID()}`,
						object: "chat.completion",
						created: Math.floor(Date.now() / 1000),
						model,
						choices: [
							{
								index: 0,
								message: { role: "assistant", content: reply },
								finish_reason: "stop",
							},
						],
					});
				} catch (err) {
					const message = err instanceof Error ? err.message : String(err);
					return jsonResponse({ error: { message } }, 502);
				} finally {
					for (const f of writtenFiles) {
						try {
							rmSync(f, { force: true });
						} catch {
							/* ignore */
						}
					}
				}
			}
			return jsonResponse({ error: { message: "Not found" } }, 404);
		},
	});
	process.stderr.write(
		`[neon-glasses-bridge] listening on http://${HOST}:${PORT} (default: gemini-4-neon-low)\n`,
	);
}
