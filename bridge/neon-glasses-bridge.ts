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

interface ChatToolCall {
	id?: string;
	type?: string;
	function?: {
		name?: string;
		arguments?: string;
	};
}

interface ChatMessage {
	role?: string;
	content?: unknown;
	tool_calls?: ChatToolCall[];
	tool_call_id?: string;
	name?: string;
}

interface ChatToolSpec {
	type?: string;
	function?: {
		name?: string;
		description?: string;
		parameters?: unknown;
	};
}

export function extractPromptAndImages(
	messages: ChatMessage[],
	tools?: ChatToolSpec[],
	toolChoice?: unknown,
): {
	prompt: string;
	images: Array<{ ext: string; bytes: Buffer }>;
	allowedTools: Set<string>;
} {
	const systemParts: string[] = [];
	const historyLines: string[] = [];
	const images: Array<{ ext: string; bytes: Buffer }> = [];
	const allowedTools = new Set<string>();

	for (const msg of messages) {
		const role = (msg.role ?? "user").toLowerCase();
		if (role === "tool") {
			const txt = typeof msg.content === "string" ? msg.content.trim() : JSON.stringify(msg.content ?? "");
			historyLines.push(`ToolResult(${msg.tool_call_id ?? msg.name ?? "tool"}): ${txt}`);
			continue;
		}
		if (role === "assistant" && Array.isArray(msg.tool_calls) && msg.tool_calls.length > 0) {
			const calls = msg.tool_calls
				.map((tc) => `${tc.function?.name ?? "tool"}(${tc.function?.arguments ?? "{}"})`)
				.join(", ");
			historyLines.push(`AssistantToolCall: ${calls}`);
			if (typeof msg.content === "string" && msg.content.trim()) {
				historyLines.push(`Assistant: ${msg.content.trim()}`);
			}
			continue;
		}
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
	const transcript = historyLines.slice(-14).join("\n");

	let toolBlock = "";
	const activeTools = Array.isArray(tools) && toolChoice !== "none" ? tools : [];
	if (activeTools.length > 0) {
		const compactSpecs: Array<{ name: string; description: string; parameters: unknown }> = [];
		for (const t of activeTools) {
			const fn = t?.function;
			const name = (fn?.name ?? "").trim();
			if (!name) continue;
			allowedTools.add(name);
			compactSpecs.push({
				name,
				description: (fn?.description ?? "").trim(),
				parameters: fn?.parameters ?? {},
			});
		}
		if (compactSpecs.length > 0) {
			toolBlock =
				`\n\nAvailable client tools (JSON schema):\n${JSON.stringify(compactSpecs)}\n\n` +
				`TOOL CALLING CONTRACT:\n` +
				`- Do NOT run any local CLI/workspace/shell tools yourself (only read_file if an explicit camera frame path is attached).\n` +
				`- If fulfilling the user's latest turn requires calling one or more client tools above (and their ToolResult is not already shown in Conversation), output ONLY a raw JSON object with zero prose and no markdown fences:\n` +
				`  {"tool_calls":[{"name":"<tool_name>","arguments":{...}}]}\n` +
				`- Otherwise (or after ToolResult is present), output ONLY the short spoken answer in plain text (no JSON, no markdown).`;
		}
	}

	return {
		prompt: `${header}${toolBlock}\n\nConversation:\n${transcript}\n\nResponse:`,
		images,
		allowedTools,
	};
}

export function parseBridgeToolCalls(
	rawReply: string,
	allowedTools: Set<string>,
): Array<{ id: string; type: "function"; function: { name: string; arguments: string } }> | null {
	if (allowedTools.size === 0) return null;
	let trimmed = rawReply.trim();
	const fenceMatch = /^```(?:json)?\s*([\s\S]*?)\s*```$/i.exec(trimmed);
	if (fenceMatch) trimmed = fenceMatch[1]!.trim();
	if (!trimmed.startsWith("{")) {
		const start = trimmed.indexOf('{"tool_calls"');
		const end = trimmed.lastIndexOf("}");
		if (start >= 0 && end > start) {
			trimmed = trimmed.slice(start, end + 1);
		} else {
			return null;
		}
	}
	try {
		const parsed = JSON.parse(trimmed) as {
			tool_calls?: Array<{ name?: string; arguments?: unknown; function?: { name?: string; arguments?: unknown } }>;
		};
		if (!Array.isArray(parsed.tool_calls) || parsed.tool_calls.length === 0) return null;
		const out: Array<{ id: string; type: "function"; function: { name: string; arguments: string } }> = [];
		for (const item of parsed.tool_calls) {
			const name = String(item.name ?? item.function?.name ?? "").trim();
			if (!name || !allowedTools.has(name)) continue;
			const rawArgs = item.arguments ?? item.function?.arguments ?? {};
			const argStr = typeof rawArgs === "string" ? rawArgs : JSON.stringify(rawArgs);
			out.push({
				id: `call_${randomUUID().replace(/-/g, "").slice(0, 16)}`,
				type: "function",
				function: { name, arguments: argStr },
			});
		}
		return out.length > 0 ? out : null;
	} catch {
		return null;
	}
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

function readNakataGatewayToken(): string {
	const envTok = (process.env.NAKATA_MOBILE_TOKEN ?? "").trim();
	if (envTok) return envTok;
	const zshPath = join(homedir(), ".zshrc");
	if (!existsSync(zshPath)) return "";
	try {
		const raw = readFileSync(zshPath, "utf8");
		const match = /^export\s+NAKATA_MOBILE_TOKEN=(.+)$/m.exec(raw);
		return (match?.[1] ?? "").trim().replace(/^['"]|['"]$/g, "");
	} catch {
		return "";
	}
}

function runOsascript(script: string, timeoutMs = 6000): Promise<string> {
	return new Promise((resolve, reject) => {
		const child = spawn("/usr/bin/osascript", ["-e", script], {
			stdio: ["ignore", "pipe", "pipe"],
		});
		let out = "";
		let err = "";
		const t = setTimeout(() => {
			child.kill("SIGTERM");
			reject(new Error("osascript timed out"));
		}, timeoutMs);
		child.stdout.setEncoding("utf8");
		child.stdout.on("data", (c: string) => {
			out += c;
		});
		child.stderr.setEncoding("utf8");
		child.stderr.on("data", (c: string) => {
			err += c;
		});
		child.on("close", (code) => {
			clearTimeout(t);
			if (code !== 0 && !out.trim()) {
				reject(new Error(err.trim() || `osascript exited ${code}`));
			} else {
				resolve(out.trim());
			}
		});
	});
}

async function handleMacTask(body: Record<string, unknown>): Promise<string> {
	const action = String(body.action ?? "nakata_agent").trim();
	const query = String(body.query ?? "").trim();
	const target = String(body.target ?? "").trim();
	const value = String(body.value ?? "").trim();
	const task = String(body.task ?? "").trim();

	if (action === "spotify_play") {
		if (!query) {
			await runOsascript('tell application "Spotify" to play');
			const info = await runOsascript(
				'if application "Spotify" is running then\ntell application "Spotify"\nif player state is playing then return (name of current track) & " - " & (artist of current track)\nend tell\nend if\nreturn ""',
			).catch(() => "");
			return info ? `Spotify devam ediyor: ${info}` : "Spotify çalmaya başladı.";
		}
		// Search public iTunes track catalog to get an exact song match or open Spotify search URI directly
		const safeQ = query.replace(/["\\]/g, "");
		const encoded = encodeURIComponent(query);
		await runOsascript(`open location "spotify:search:${encoded}"`);
		await new Promise((r) => setTimeout(r, 1200));
		await runOsascript('tell application "Spotify" to play').catch(() => {});
		return `Spotify'da "${safeQ}" açıldı.`;
	}
	if (action === "spotify_pause") {
		await runOsascript('tell application "Spotify" to pause');
		return "Spotify duraklatıldı.";
	}
	if (action === "spotify_next") {
		await runOsascript('tell application "Spotify" to next track');
		await new Promise((r) => setTimeout(r, 400));
		const info = await runOsascript(
			'tell application "Spotify" to return (name of current track) & " - " & (artist of current track)',
		).catch(() => "");
		return info ? `Sıradaki parça: ${info}` : "Sıradaki parçaya geçildi.";
	}
	if (action === "spotify_prev") {
		await runOsascript('tell application "Spotify" to previous track');
		return "Önceki parçaya dönüldü.";
	}
	if (action === "spotify_status") {
		const info = await runOsascript(
			'if application "Spotify" is running then\ntell application "Spotify"\nif player state is playing then\nreturn "Çalıyor: " & (name of current track) & " - " & (artist of current track)\nelse\nreturn "Spotify açık ama şu an duraklatılmış."\nend if\nend tell\nelse\nreturn "Spotify şu an kapalı."\nend if',
		);
		return info || "Spotify şu an kapalı.";
	}
	if (action === "mac_volume") {
		if (value === "mute") {
			await runOsascript("set volume with output muted");
			return "Mac sesi kapatıldı.";
		}
		if (value.startsWith("+") || value.startsWith("-")) {
			const delta = Number.parseInt(value, 10) || 15;
			const nextVol = await runOsascript(
				`set cur to output volume of (get volume settings)\nset nv to cur + (${delta})\nif nv > 100 then set nv to 100\nif nv < 0 then set nv to 0\nset volume output volume nv without output muted\nreturn nv`,
			);
			return `Mac ses seviyesi yüzde ${nextVol}.`;
		}
		const lvl = Math.max(0, Math.min(100, Number.parseInt(value, 10) || 50));
		await runOsascript(`set volume output volume ${lvl} without output muted`);
		return `Mac ses seviyesi yüzde ${lvl} yapıldı.`;
	}
	if (action === "mac_open") {
		if (!target) return "Açılacak uygulama veya adres belirtilmedi.";
		const safe = target.replace(/["\\]/g, "");
		if (/^https?:\/\//i.test(safe)) {
			await runOsascript(`open location "${safe}"`);
			return `Mac'te adres açıldı: ${safe}`;
		}
		await runOsascript(`tell application "${safe}" to activate`);
		return `Mac'te ${safe} açıldı.`;
	}
	if (action === "imessage_send") {
		const recipient = target.replace(/["\\]/g, "");
		const msgText = (task || query || value).replace(/["\\]/g, "");
		if (!recipient || !msgText) return "iMessage için alıcı ve mesaj metni gerekli.";
		await runOsascript(
			`tell application "Messages"\nset targetService to 1st account whose service type = iMessage\nset targetBuddy to participant "${recipient}" of targetService\nsend "${msgText}" to targetBuddy\nend tell`,
			10_000,
		);
		return `${recipient} kişisine iMessage gönderildi.`;
	}

	// Full agentic Mac / WhatsApp / Instagram / iPhone Mirroring / terminal / workspace execution
	// via FREE Google AI Pro OAuth (`agy --model gemini-4-neon-low`) in /Users/macmini.
	const instruction = task || query || target;
	if (!instruction) return "Görev metni boş.";
	const agentPrompt =
		`Sen Atakan'ın Ray-Ban gözlüğünden konuşan Mac mini operatörü Nakata'sın. ` +
		`Aşağıdaki görevi Mac mini üzerinde doğrudan icra et (gerekirse bash, osascript, cua-driver, WhatsApp, iPhone Mirroring, tarayıcı veya dosya araçlarını kullan). ` +
		`Sonucu doğrudan kulaklığa sesli okunacağı için 1-2 kısa cümlede, emojisiz, yıldızsız/markdown'sız, doğal Türkçe olarak yaz:\n\nGörev: ${instruction}`;

	try {
		return await new Promise<string>((resolve, reject) => {
			const child = spawn(
				AGY_BIN,
				[
					"--disable-slash-commands",
					"--dangerously-skip-permissions",
					"--model",
					"gemini-4-neon-low",
					"-p",
					agentPrompt,
				],
				{
					cwd: homedir(),
					env: { ...process.env, AGY_AUTO_COMPACT: "0" },
					stdio: ["ignore", "pipe", "pipe"],
				},
			);
			let stdout = "";
			let stderr = "";
			const timer = setTimeout(() => {
				child.kill("SIGTERM");
				reject(new Error("Mac OAuth agent timed out after 55s"));
			}, 55_000);
			child.stdout.setEncoding("utf8");
			child.stdout.on("data", (c: string) => {
				stdout += c;
			});
			child.stderr.setEncoding("utf8");
			child.stderr.on("data", (c: string) => {
				stderr += c;
			});
			child.on("error", (e) => {
				clearTimeout(timer);
				reject(e);
			});
			child.on("close", (code) => {
				clearTimeout(timer);
				const cleaned = stdout.trim();
				if (code !== 0 && !cleaned) {
					reject(new Error(stderr.trim() || `agy exited ${code}`));
					return;
				}
				resolve(cleaned || "Görev tamamlandı.");
			});
		});
	} catch (agyErr) {
		// Secondary fallback to local nakata-gateway (:8787)
		const gwToken = readNakataGatewayToken();
		const headers: Record<string, string> = { "Content-Type": "application/json" };
		if (gwToken) headers.Authorization = `Bearer ${gwToken}`;
		const resp = await fetch("http://127.0.0.1:8787/v1/messages", {
			method: "POST",
			headers,
			body: JSON.stringify({
				text: `[Ray-Ban Gözlük Sesli Komutu — 1-2 kısa cümlede emojisiz Türkçe özetle]: ${instruction}`,
				conversation_id: "glasses-live-mac",
				request_id: randomUUID(),
				profile: "m",
			}),
			signal: AbortSignal.timeout(45_000),
		});
		const data = (await resp.json().catch(() => ({}))) as {
			ok?: boolean;
			result?: string;
			error?: string;
		};
		if (!resp.ok || !data.ok || !data.result) {
			throw agyErr;
		}
		return data.result.trim();
	}
}

interface MediaStreamEntry {
	upstreamURL: string;
	title: string;
	createdAt: number;
}

const YTDLP_BIN = existsSync("/Library/Frameworks/Python.framework/Versions/3.12/bin/yt-dlp")
	? "/Library/Frameworks/Python.framework/Versions/3.12/bin/yt-dlp"
	: "yt-dlp";

const mediaStreams = new Map<string, MediaStreamEntry>();

function pruneMediaStreams(): void {
	const cutoff = Date.now() - 2 * 60 * 60 * 1000;
	for (const [k, v] of mediaStreams) {
		if (v.createdAt < cutoff) mediaStreams.delete(k);
	}
}

function resolveYouTubeAudio(query: string): Promise<{ id: string; title: string }> {
	pruneMediaStreams();
	return new Promise((resolve, reject) => {
		const target = /^https?:\/\//i.test(query) ? query : `ytsearch1:${query}`;
		const child = spawn(
			YTDLP_BIN,
			[
				"--no-playlist",
				"--no-warnings",
				"-f",
				"bestaudio[ext=m4a]/bestaudio",
				"--print",
				"%(title)s",
				"--get-url",
				target,
			],
			{ stdio: ["ignore", "pipe", "pipe"] },
		);
		let out = "";
		let err = "";
		const timer = setTimeout(() => {
			child.kill("SIGTERM");
			reject(new Error("YouTube arama zaman aşımına uğradı"));
		}, 18_000);
		child.stdout.setEncoding("utf8");
		child.stdout.on("data", (c: string) => {
			out += c;
		});
		child.stderr.setEncoding("utf8");
		child.stderr.on("data", (c: string) => {
			err += c;
		});
		child.on("error", (e) => {
			clearTimeout(timer);
			reject(e);
		});
		child.on("close", (code) => {
			clearTimeout(timer);
			const lines = out
				.split("\n")
				.map((l) => l.trim())
				.filter(Boolean);
			const urlLine = lines.find((l) => l.startsWith("http"));
			const titleLine = lines.find((l) => !l.startsWith("http")) ?? query;
			if (code !== 0 || !urlLine) {
				reject(new Error(err.trim() || "YouTube ses akışı bulunamadı"));
				return;
			}
			const id = randomUUID();
			mediaStreams.set(id, {
				upstreamURL: urlLine,
				title: titleLine,
				createdAt: Date.now(),
			});
			resolve({ id, title: titleLine });
		});
	});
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
		idleTimeout: 120,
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
			if (req.method === "POST" && url.pathname === "/v1/mac/task") {
				if (req.headers.get("x-forwarded-for") || req.headers.get("cf-connecting-ip")) {
					return jsonResponse({ error: { message: "Direct LAN/Tailscale connection required" } }, 403);
				}
				const clientIP = server.requestIP(req)?.address ?? "";
				if (!isPrivateOrTailscaleIP(clientIP)) {
					return jsonResponse({ error: { message: "Forbidden outside LAN/Tailscale" } }, 403);
				}
				try {
					const body = (await req.json()) as Record<string, unknown>;
					const result = await handleMacTask(body);
					return jsonResponse({ ok: true, result });
				} catch (err) {
					const message = err instanceof Error ? err.message : String(err);
					return jsonResponse({ error: { message } }, 502);
				}
			}
			if (req.method === "GET" && url.pathname === "/v1/media/youtube") {
				const clientIP = server.requestIP(req)?.address ?? "";
				if (!isPrivateOrTailscaleIP(clientIP)) {
					return jsonResponse({ error: { message: "Forbidden outside LAN/Tailscale" } }, 403);
				}
				const q = (url.searchParams.get("q") ?? "").trim();
				if (!q) return jsonResponse({ error: { message: "Missing query parameter q" } }, 400);
				try {
					const resolved = await resolveYouTubeAudio(q);
					return jsonResponse({
						ok: true,
						id: resolved.id,
						title: resolved.title,
						streamPath: `/v1/media/stream/${resolved.id}.m4a`,
					});
				} catch (err) {
					const message = err instanceof Error ? err.message : String(err);
					return jsonResponse({ error: { message } }, 502);
				}
			}
			if (req.method === "GET" && url.pathname.startsWith("/v1/media/stream/")) {
				const clientIP = server.requestIP(req)?.address ?? "";
				if (!isPrivateOrTailscaleIP(clientIP)) {
					return jsonResponse({ error: { message: "Forbidden outside LAN/Tailscale" } }, 403);
				}
				const rawId = url.pathname.slice("/v1/media/stream/".length).replace(/\.m4a$/i, "");
				const entry = mediaStreams.get(rawId);
				if (!entry) {
					return jsonResponse({ error: { message: "Stream expired or not found" } }, 404);
				}
				const upstreamHeaders: Record<string, string> = {};
				const range = req.headers.get("range");
				if (range) upstreamHeaders.Range = range;
				const upstream = await fetch(entry.upstreamURL, { headers: upstreamHeaders });
				const respHeaders = new Headers({
					"content-type": upstream.headers.get("content-type") ?? "audio/mp4",
					"accept-ranges": "bytes",
					"access-control-allow-origin": "*",
				});
				const cl = upstream.headers.get("content-length");
				if (cl) respHeaders.set("content-length", cl);
				const cr = upstream.headers.get("content-range");
				if (cr) respHeaders.set("content-range", cr);
				return new Response(upstream.body, {
					status: upstream.status,
					headers: respHeaders,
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
						tools?: ChatToolSpec[];
						tool_choice?: unknown;
					};
					const model = normalizeNeonModel(body.model);
					const { prompt, images, allowedTools } = extractPromptAndImages(
						body.messages ?? [],
						body.tools,
						body.tool_choice,
					);
					for (const img of images) {
						const filePath = join(FRAME_DIR, `frame-${randomUUID()}.${img.ext}`);
						writeFileSync(filePath, img.bytes, { mode: 0o600 });
						writtenFiles.push(filePath);
					}
					const reply = await runAgyPrompt(model, prompt, writtenFiles);
					const toolCalls = parseBridgeToolCalls(reply, allowedTools);
					if (toolCalls) {
						return jsonResponse({
							id: `chatcmpl-${randomUUID()}`,
							object: "chat.completion",
							created: Math.floor(Date.now() / 1000),
							model,
							choices: [
								{
									index: 0,
									message: {
										role: "assistant",
										content: null,
										tool_calls: toolCalls,
									},
									finish_reason: "tool_calls",
								},
							],
						});
					}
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
