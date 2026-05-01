/**
 * Dome Pi extension
 *
 * Reads contexts saved by dome.nvim from .pi/dome-contexts.jsonl and exposes
 * them to Pi as an LLM tool plus slash commands.
 */

import { readFile } from "node:fs/promises";
import { isAbsolute, resolve } from "node:path";
import { StringEnum } from "@mariozechner/pi-ai";
import { getMarkdownTheme, type ExtensionAPI, type ExtensionContext } from "@mariozechner/pi-coding-agent";
import { Markdown } from "@mariozechner/pi-tui";
import { Type, type Static } from "typebox";

const DEFAULT_CONTEXT_FILE = ".pi/dome-contexts.jsonl";
const DEFAULT_LIMIT = 10;
const MAX_LIMIT = 50;
const DEFAULT_MAX_TEXT_BYTES = 24 * 1024;
const MAX_TOOL_OUTPUT_BYTES = 48 * 1024;
const DOME_CONTEXT_WIDGET_ID = "dome-context";
const DOME_CONTEXT_CUSTOM_TYPE = "dome-context";

type TextRange = {
	startLine?: number;
	endLine?: number;
	text?: string;
	truncated?: boolean;
};

type Diagnostic = {
	line?: number;
	col?: number;
	endLine?: number;
	endCol?: number;
	severity?: string;
	source?: string;
	code?: string | number;
	message?: string;
};

type LocationSnippet = {
	file?: string;
	absoluteFile?: string;
	line?: number;
	col?: number;
	endLine?: number;
	endCol?: number;
	text?: string;
};

type SymbolInfo = LocationSnippet & {
	name?: string;
	kind?: number;
	kindName?: string;
	detail?: string;
};

type References = {
	total?: number;
	items?: LocationSnippet[];
	truncated?: boolean;
};

type CallHierarchy = {
	symbol?: SymbolInfo | null;
	totalIncoming?: number;
	totalOutgoing?: number;
	incoming?: Array<{ from?: SymbolInfo | null; calls?: LocationSnippet[] }>;
	outgoing?: Array<{ to?: SymbolInfo | null; calls?: LocationSnippet[] }>;
	truncated?: boolean;
};

type DomeRecord = {
	source?: string;
	version?: number;
	id?: string;
	createdAt?: string;
	cwd?: string;
	file?: string;
	absoluteFile?: string;
	filetype?: string;
	buftype?: string;
	modified?: boolean;
	cursor?: { line?: number; col?: number };
	symbolPosition?: { line?: number; col?: number };
	title?: string;
	selection?: TextRange | null;
	surroundingText?: TextRange | null;
	treesitter?: {
		node?: string;
		range?: { startLine?: number; startCol?: number; endLine?: number; endCol?: number };
		ancestors?: string[];
	} | null;
	lsp?: { hover?: { client?: string; text?: string; truncated?: boolean } } | Record<string, unknown> | null;
	references?: References | null;
	callHierarchy?: CallHierarchy | null;
	diagnostics?: Diagnostic[];
	_originalLine?: number;
};

type LoadedContexts = {
	path: string;
	records: DomeRecord[];
	parseErrors: string[];
};

const DomeContextParams = Type.Object({
	action: StringEnum(["list", "search", "get", "path"] as const, {
		description: "Operation to perform. `get` accepts `id` or recent `index` (1 = newest).",
	}),
	id: Type.Optional(Type.String({ description: "Context id to fetch for action=get." })),
	index: Type.Optional(Type.Number({ description: "Recent-context index to fetch for action=get. 1 is newest after filters." })),
	query: Type.Optional(Type.String({ description: "Search text matched against title, file, code text, hover, and diagnostics." })),
	file: Type.Optional(Type.String({ description: "Filter by file path substring." })),
	limit: Type.Optional(Type.Number({ description: `Maximum contexts to return for list/search (default ${DEFAULT_LIMIT}, max ${MAX_LIMIT}).` })),
	format: Type.Optional(StringEnum(["summary", "full"] as const, { description: "Output detail for action=get." })),
	includeText: Type.Optional(Type.Boolean({ description: "Include short text snippets in list/search results." })),
	contextFile: Type.Optional(Type.String({ description: `Path to Dome JSONL file. Defaults to ${DEFAULT_CONTEXT_FILE} under Pi cwd.` })),
	maxTextBytes: Type.Optional(Type.Number({ description: `Maximum code/hover text bytes to include per fetched context (default ${DEFAULT_MAX_TEXT_BYTES}).` })),
});

type DomeContextParams = Static<typeof DomeContextParams>;

function normalizeLimit(limit: number | undefined): number {
	if (!Number.isFinite(limit ?? NaN)) return DEFAULT_LIMIT;
	return Math.max(1, Math.min(MAX_LIMIT, Math.floor(limit as number)));
}

function normalizeMaxTextBytes(value: number | undefined): number {
	if (!Number.isFinite(value ?? NaN)) return DEFAULT_MAX_TEXT_BYTES;
	return Math.max(1_000, Math.min(200_000, Math.floor(value as number)));
}

function resolveContextPath(cwd: string, contextFile?: string): string {
	const raw = (contextFile?.trim() || DEFAULT_CONTEXT_FILE).replace(/^@/, "");
	return isAbsolute(raw) ? raw : resolve(cwd, raw);
}

async function loadContexts(cwd: string, contextFile?: string): Promise<LoadedContexts> {
	const path = resolveContextPath(cwd, contextFile);
	let text: string;
	try {
		text = await readFile(path, "utf8");
	} catch (error) {
		const message = error instanceof Error ? error.message : String(error);
		return { path, records: [], parseErrors: [`Could not read ${path}: ${message}`] };
	}

	const records: DomeRecord[] = [];
	const parseErrors: string[] = [];
	const lines = text.split(/\r?\n/);
	for (let i = 0; i < lines.length; i++) {
		const line = lines[i]?.trim();
		if (!line) continue;
		try {
			const value = JSON.parse(line) as unknown;
			if (value && typeof value === "object") {
				records.push({ ...(value as DomeRecord), _originalLine: i + 1 });
			} else {
				parseErrors.push(`Line ${i + 1}: JSON value is not an object`);
			}
		} catch (error) {
			const message = error instanceof Error ? error.message : String(error);
			parseErrors.push(`Line ${i + 1}: ${message}`);
		}
	}

	return { path, records, parseErrors };
}

function textOf(value: unknown): string {
	return typeof value === "string" ? value : "";
}

function searchableText(record: DomeRecord): string {
	const diagnostics = record.diagnostics ?? [];
	const hover = record.lsp && "hover" in record.lsp ? record.lsp.hover : undefined;
	const references = record.references?.items ?? [];
	const incoming = record.callHierarchy?.incoming ?? [];
	const outgoing = record.callHierarchy?.outgoing ?? [];
	return [
		record.id,
		record.title,
		record.file,
		record.absoluteFile,
		record.filetype,
		record.selection?.text,
		record.surroundingText?.text,
		record.treesitter?.node,
		record.treesitter?.ancestors?.join(" "),
		hover && typeof hover === "object" && "text" in hover ? textOf(hover.text) : "",
		record.callHierarchy?.symbol?.name,
		record.callHierarchy?.symbol?.detail,
		...references.flatMap((ref) => [ref.file, ref.absoluteFile, ref.text]),
		...incoming.flatMap((call) => [call.from?.name, call.from?.detail, call.from?.file, ...(call.calls ?? []).flatMap((loc) => [loc.file, loc.text])]),
		...outgoing.flatMap((call) => [call.to?.name, call.to?.detail, call.to?.file, ...(call.calls ?? []).flatMap((loc) => [loc.file, loc.text])]),
		...diagnostics.flatMap((diagnostic) => [diagnostic.severity, diagnostic.source, String(diagnostic.code ?? ""), diagnostic.message]),
	]
		.filter(Boolean)
		.join("\n")
		.toLowerCase();
}

function filterRecords(records: DomeRecord[], params: Pick<DomeContextParams, "query" | "file">): DomeRecord[] {
	const query = params.query?.trim().toLowerCase();
	const file = params.file?.trim().toLowerCase();
	return records.filter((record) => {
		if (file) {
			const haystack = `${record.file ?? ""}\n${record.absoluteFile ?? ""}`.toLowerCase();
			if (!haystack.includes(file)) return false;
		}
		if (query && !searchableText(record).includes(query)) return false;
		return true;
	});
}

function recentFirst(records: DomeRecord[]): DomeRecord[] {
	return [...records].reverse();
}

function location(record: DomeRecord): string {
	const file = record.file || record.absoluteFile || "[unnamed buffer]";
	const line = record.cursor?.line;
	const col = record.cursor?.col;
	return line ? `${file}:${line}${col ? `:${col}` : ""}` : file;
}

function diagnosticCounts(record: DomeRecord): string {
	const diagnostics = record.diagnostics ?? [];
	if (diagnostics.length === 0) return "";
	const errors = diagnostics.filter((d) => d.severity === "ERROR").length;
	const warnings = diagnostics.filter((d) => d.severity === "WARN").length;
	const other = diagnostics.length - errors - warnings;
	const parts = [];
	if (errors) parts.push(`${errors} error${errors === 1 ? "" : "s"}`);
	if (warnings) parts.push(`${warnings} warning${warnings === 1 ? "" : "s"}`);
	if (other) parts.push(`${other} other diagnostic${other === 1 ? "" : "s"}`);
	return parts.length ? parts.join(", ") : `${diagnostics.length} diagnostics`;
}

function briefRecord(record: DomeRecord, index?: number): string {
	const prefix = index === undefined ? "" : `#${index} `;
	const title = record.title ? ` — ${record.title}` : "";
	const modified = record.modified ? " [modified]" : "";
	const counts = diagnosticCounts(record);
	const diagnostics = counts ? ` (${counts})` : "";
	const refs = record.references?.total ? ` [${record.references.total} refs]` : "";
	const incoming = record.callHierarchy?.totalIncoming ? ` [${record.callHierarchy.totalIncoming} callers]` : "";
	const created = record.createdAt ? `${record.createdAt} ` : "";
	return `${prefix}${created}${location(record)}${title}${modified}${diagnostics}${refs}${incoming}`;
}

function truncateByBytes(text: string, maxBytes: number): { text: string; truncated: boolean } {
	if (Buffer.byteLength(text, "utf8") <= maxBytes) return { text, truncated: false };
	let end = Math.min(text.length, maxBytes);
	while (end > 0 && Buffer.byteLength(text.slice(0, end), "utf8") > maxBytes) {
		end = Math.floor(end * 0.9);
	}
	return {
		text: `${text.slice(0, end)}\n[truncated by dome pi extension: exceeded ${maxBytes} bytes]`,
		truncated: true,
	};
}

function fenceLanguage(record: DomeRecord): string {
	return (record.filetype || "text").replace(/[^a-zA-Z0-9_+-]/g, "") || "text";
}

function escapeFence(text: string): string {
	return text.replace(/```/g, "`\u200b``");
}

function numberLines(range: TextRange, maxTextBytes: number): string {
	const raw = range.text ?? "";
	const { text, truncated } = truncateByBytes(raw, maxTextBytes);
	const start = range.startLine ?? 1;
	const lines = text.split(/\r?\n/);
	const width = String(start + lines.length).length;
	const numbered = lines.map((line, i) => `${String(start + i).padStart(width, " ")} | ${line}`).join("\n");
	const note = range.truncated || truncated ? "\n[truncated]" : "";
	return `${escapeFence(numbered)}${note}`;
}

function formatDiagnostics(record: DomeRecord, limit = 12): string[] {
	const diagnostics = record.diagnostics ?? [];
	if (diagnostics.length === 0) return [];
	const lines = [`Diagnostics (${diagnostics.length}${diagnostics.length > limit ? `, showing ${limit}` : ""}):`];
	for (const diagnostic of diagnostics.slice(0, limit)) {
		const code = diagnostic.code === undefined ? "" : ` ${diagnostic.code}`;
		const source = diagnostic.source ? ` ${diagnostic.source}` : "";
		const loc = diagnostic.line ? `${diagnostic.line}${diagnostic.col ? `:${diagnostic.col}` : ""}` : "?";
		lines.push(`- ${diagnostic.severity ?? "DIAG"}${source}${code} @ ${loc}: ${diagnostic.message ?? ""}`);
	}
	return lines;
}

function locLabel(loc?: LocationSnippet | null): string {
	if (!loc) return "?";
	const file = loc.file || loc.absoluteFile || "?";
	return `${file}${loc.line ? `:${loc.line}` : ""}${loc.col ? `:${loc.col}` : ""}`;
}

function oneLine(text?: string): string {
	return text ? text.replace(/\s+/g, " ").trim() : "";
}

function symbolLabel(symbol?: SymbolInfo | null): string {
	if (!symbol) return "?";
	const kind = symbol.kindName ? `${symbol.kindName} ` : "";
	const detail = symbol.detail ? ` — ${symbol.detail}` : "";
	return `${kind}${symbol.name ?? "?"} at ${locLabel(symbol)}${detail}`;
}

function formatReferences(record: DomeRecord, limit = 12): string[] {
	if (!record.references) return [];
	const refs = record.references.items ?? [];
	const total = record.references.total ?? refs.length;
	if (total === 0 && refs.length === 0) return [];
	const shown = refs.slice(0, limit);
	const lines = [`References (${total}${total > shown.length ? `, showing ${shown.length}` : ""}${record.references.truncated ? ", truncated by Dome" : ""}):`];
	for (const ref of shown) {
		const snippet = oneLine(ref.text);
		lines.push(`- ${locLabel(ref)}${snippet ? `: ${snippet}` : ""}`);
	}
	return lines;
}

function formatCallHierarchy(record: DomeRecord, limit = 10): string[] {
	const hierarchy = record.callHierarchy;
	if (!hierarchy) return [];
	const lines: string[] = [];
	if (hierarchy.symbol) lines.push(`Selected symbol: ${symbolLabel(hierarchy.symbol)}`);

	const incoming = hierarchy.incoming ?? [];
	if (incoming.length) {
		lines.push(`Incoming calls (${hierarchy.totalIncoming ?? incoming.length}${hierarchy.totalIncoming && hierarchy.totalIncoming > incoming.length ? `, showing ${incoming.length}` : ""}):`);
		for (const call of incoming.slice(0, limit)) {
			lines.push(`- from ${symbolLabel(call.from)}`);
			for (const site of (call.calls ?? []).slice(0, 3)) {
				const snippet = oneLine(site.text);
				lines.push(`  - ${locLabel(site)}${snippet ? `: ${snippet}` : ""}`);
			}
		}
	}

	const outgoing = hierarchy.outgoing ?? [];
	if (outgoing.length) {
		lines.push(`Outgoing calls (${hierarchy.totalOutgoing ?? outgoing.length}${hierarchy.totalOutgoing && hierarchy.totalOutgoing > outgoing.length ? `, showing ${outgoing.length}` : ""}):`);
		for (const call of outgoing.slice(0, limit)) {
			lines.push(`- to ${symbolLabel(call.to)}`);
			for (const site of (call.calls ?? []).slice(0, 3)) {
				const snippet = oneLine(site.text);
				lines.push(`  - call site ${locLabel(site)}${snippet ? `: ${snippet}` : ""}`);
			}
		}
	}

	if (hierarchy.truncated) lines.push("[call hierarchy truncated by Dome]");
	return lines;
}

function formatContext(record: DomeRecord, options: { format: "summary" | "full"; maxTextBytes: number }): string {
	const lines: string[] = [];
	lines.push("Dome Neovim context.");
	lines.push("This context was captured from Neovim and may include unsaved buffer text.");
	lines.push("If `buffer modified: true`, prefer the captured text below over reading the file from disk.");
	lines.push(`- id: ${record.id ?? "[missing]"}`);
	if (record.title) lines.push(`- title: ${record.title}`);
	if (record.createdAt) lines.push(`- saved: ${record.createdAt}`);
	if (record.cwd) lines.push(`- cwd: ${record.cwd}`);
	lines.push(`- location: ${location(record)}`);
	if (record.filetype) lines.push(`- filetype: ${record.filetype}`);
	if (record.modified) lines.push("- buffer modified: true (text may include unsaved changes)");
	if (record.treesitter?.node) {
		lines.push(`- treesitter node: ${record.treesitter.node}`);
		if (record.treesitter.ancestors?.length) lines.push(`- treesitter ancestors: ${record.treesitter.ancestors.join(" > ")}`);
	}

	const hover = record.lsp && "hover" in record.lsp ? record.lsp.hover : undefined;
	if (hover && typeof hover === "object" && "text" in hover && typeof hover.text === "string") {
		const { text } = truncateByBytes(hover.text, Math.min(4_000, options.maxTextBytes));
		lines.push("");
		lines.push(`LSP hover${"client" in hover && hover.client ? ` (${hover.client})` : ""}:`);
		lines.push(escapeFence(text));
	}

	const diagnostics = formatDiagnostics(record);
	if (diagnostics.length) {
		lines.push("");
		lines.push(...diagnostics);
	}

	const references = formatReferences(record);
	if (references.length) {
		lines.push("");
		lines.push(...references);
	}

	const callHierarchy = formatCallHierarchy(record);
	if (callHierarchy.length) {
		lines.push("");
		lines.push(...callHierarchy);
	}

	const textBudget = options.maxTextBytes;
	if (record.selection?.text) {
		lines.push("");
		lines.push(`Selection (${record.selection.startLine ?? "?"}-${record.selection.endLine ?? "?"}):`);
		lines.push(`\`\`\`${fenceLanguage(record)}`);
		lines.push(numberLines(record.selection, textBudget));
		lines.push("```");
	}

	if (options.format === "full" && record.surroundingText?.text) {
		lines.push("");
		lines.push(`Surrounding text (${record.surroundingText.startLine ?? "?"}-${record.surroundingText.endLine ?? "?"}):`);
		lines.push(`\`\`\`${fenceLanguage(record)}`);
		lines.push(numberLines(record.surroundingText, textBudget));
		lines.push("```");
	} else if (options.format === "summary" && !record.selection?.text && record.surroundingText?.text) {
		const snippet = truncateByBytes(record.surroundingText.text, 1_500).text;
		lines.push("");
		lines.push("Snippet:");
		lines.push(`\`\`\`${fenceLanguage(record)}`);
		lines.push(escapeFence(snippet));
		lines.push("```");
	}

	return truncateByBytes(lines.join("\n"), MAX_TOOL_OUTPUT_BYTES).text;
}

function formatList(records: DomeRecord[], options: { includeText?: boolean; maxTextBytes: number }): string {
	if (records.length === 0) return "No Dome contexts matched.";
	const lines = records.map((record, i) => briefRecord(record, i + 1));
	if (options.includeText) {
		return records
			.map((record, i) => {
				const header = briefRecord(record, i + 1);
				const text = record.selection?.text ?? record.surroundingText?.text;
				if (!text) return header;
				return `${header}\n${truncateByBytes(text, Math.min(1_500, options.maxTextBytes)).text}`;
			})
			.join("\n\n");
	}
	return lines.join("\n");
}

function findByIdOrIndex(records: DomeRecord[], params: Pick<DomeContextParams, "id" | "index">): DomeRecord | undefined {
	if (params.id) return records.find((record) => record.id === params.id);
	const index = params.index === undefined ? 1 : Math.floor(params.index);
	if (index < 1 || index > records.length) return undefined;
	return records[index - 1];
}

function summarizeDetails(record: DomeRecord, index: number) {
	return {
		index,
		id: record.id,
		createdAt: record.createdAt,
		cwd: record.cwd,
		file: record.file,
		absoluteFile: record.absoluteFile,
		cursor: record.cursor,
		symbolPosition: record.symbolPosition,
		title: record.title,
		modified: record.modified,
		references: record.references?.total,
		incomingCalls: record.callHierarchy?.totalIncoming,
		outgoingCalls: record.callHierarchy?.totalOutgoing,
		diagnostics: diagnosticCounts(record),
	};
}

async function loadAndFilter(ctx: ExtensionContext, params: DomeContextParams): Promise<LoadedContexts & { filteredRecent: DomeRecord[] }> {
	const loaded = await loadContexts(ctx.cwd, params.contextFile);
	const filteredRecent = recentFirst(filterRecords(loaded.records, params));
	return { ...loaded, filteredRecent };
}

type PendingDomeContext = {
	content: string;
	details: ReturnType<typeof summarizeDetails> & { source: "selected" | "latest"; path: string };
	widgetLines: string[];
};

function formatWidgetContext(content: string): string[] {
	return ["Dome context attached to next request (full inserted context)", "Use /dome-clear to remove.", "", ...content.split(/\r?\n/)];
}

function createPendingContext(record: DomeRecord, options: { source: "selected" | "latest"; path: string; index: number }): PendingDomeContext {
	const content = `Use this attached Dome Neovim context for the user's next request.\n\n${formatContext(record, {
		format: "full",
		maxTextBytes: DEFAULT_MAX_TEXT_BYTES,
	})}`;
	return {
		content,
		details: { ...summarizeDetails(record, options.index), source: options.source, path: options.path },
		widgetLines: formatWidgetContext(content),
	};
}

function installCommands(pi: ExtensionAPI, state: { setPending: (ctx: ExtensionContext, pending: PendingDomeContext) => void; clearPending: (ctx: ExtensionContext) => boolean }) {
	pi.registerCommand("dome", {
		description: "Pick a saved Dome Neovim context and attach it to the next request",
		handler: async (args, ctx) => {
			const query = args.trim() || undefined;
			const loaded = await loadContexts(ctx.cwd);
			const records = recentFirst(filterRecords(loaded.records, { query })).slice(0, 30);
			if (loaded.records.length === 0) {
				ctx.ui.notify(`No Dome contexts found at ${loaded.path}`, "warning");
				return;
			}
			if (records.length === 0) {
				ctx.ui.notify(query ? `No Dome contexts matched: ${query}` : "No Dome contexts matched", "info");
				return;
			}

			const items = records.map((record, i) => briefRecord(record, i + 1));
			const selected = await ctx.ui.select("Dome contexts", items);
			if (!selected) return;
			const selectedIndex = items.indexOf(selected);
			const record = records[selectedIndex];
			if (!record) return;

			state.setPending(ctx, createPendingContext(record, { source: "selected", path: loaded.path, index: selectedIndex + 1 }));
		},
	});

	pi.registerCommand("dome-latest", {
		description: "Attach the newest saved Dome Neovim context to the next request",
		handler: async (_args, ctx) => {
			const loaded = await loadContexts(ctx.cwd);
			const record = recentFirst(loaded.records)[0];
			if (!record) {
				ctx.ui.notify(`No Dome contexts found at ${loaded.path}`, "warning");
				return;
			}
			state.setPending(ctx, createPendingContext(record, { source: "latest", path: loaded.path, index: 1 }));
		},
	});

	pi.registerCommand("dome-clear", {
		description: "Remove the pending Dome context from the next request",
		handler: async (_args, ctx) => {
			const cleared = state.clearPending(ctx);
			ctx.ui.notify(cleared ? "Cleared pending Dome context" : "No pending Dome context", "info");
		},
	});

	pi.registerCommand("dome-path", {
		description: "Show the Dome context JSONL path for this Pi cwd",
		handler: async (_args, ctx) => {
			ctx.ui.notify(resolveContextPath(ctx.cwd), "info");
		},
	});
}

export default function domeExtension(pi: ExtensionAPI) {
	let pendingDomeContext: PendingDomeContext | undefined;

	const clearPending = (ctx: ExtensionContext): boolean => {
		const hadPending = pendingDomeContext !== undefined;
		pendingDomeContext = undefined;
		ctx.ui.setWidget(DOME_CONTEXT_WIDGET_ID, undefined);
		return hadPending;
	};

	installCommands(pi, {
		setPending(ctx, pending) {
			pendingDomeContext = pending;
			ctx.ui.setWidget(DOME_CONTEXT_WIDGET_ID, (_tui, _theme) => new Markdown(pending.widgetLines.join("\n"), 1, 0, getMarkdownTheme()));
			ctx.ui.notify("Dome context attached to your next request", "info");
		},
		clearPending,
	});

	pi.on("before_agent_start", async (_event, ctx) => {
		if (!pendingDomeContext) return;
		const pending = pendingDomeContext;
		clearPending(ctx);
		return {
			message: {
				customType: DOME_CONTEXT_CUSTOM_TYPE,
				content: pending.content,
				display: false,
				details: pending.details,
			},
		};
	});

	pi.registerTool({
		name: "dome_contexts",
		label: "Dome Contexts",
		description:
			"List, search, and fetch Neovim contexts saved by dome.nvim from .pi/dome-contexts.jsonl. Contexts can include unsaved buffer text, selection, diagnostics, Tree-sitter, LSP hover, references, and call hierarchy.",
		promptSnippet: "List, search, and fetch Neovim contexts saved by dome.nvim",
		promptGuidelines: [
			"Use dome_contexts when the user refers to Dome, saved Neovim context, current editor context, cursor, selection, diagnostics, Tree-sitter, LSP hover, references, callers, callees, or call hierarchy.",
			"Prefer dome_contexts over reading files when the user may have unsaved Neovim buffer changes, because Dome snapshots can include modified in-memory text.",
		],
		parameters: DomeContextParams,

		async execute(_toolCallId, params, _signal, _onUpdate, ctx) {
			if (params.action === "path") {
				const path = resolveContextPath(ctx.cwd, params.contextFile);
				return { content: [{ type: "text", text: path }], details: { path } };
			}

			const loaded = await loadAndFilter(ctx, params);
			const limit = normalizeLimit(params.limit);
			const maxTextBytes = normalizeMaxTextBytes(params.maxTextBytes);
			const parseWarning = loaded.parseErrors.length ? `\n\nParse warnings:\n${loaded.parseErrors.slice(0, 5).join("\n")}` : "";

			if (params.action === "get") {
				const record = findByIdOrIndex(loaded.filteredRecent, params);
				if (!record) {
					return {
						content: [
							{
								type: "text",
								text: `No Dome context found for ${params.id ? `id ${params.id}` : `index ${params.index ?? 1}`}.${parseWarning}`,
							},
						],
						details: { path: loaded.path, count: loaded.records.length, matched: loaded.filteredRecent.length, parseErrors: loaded.parseErrors },
					};
				}
				const text = `${formatContext(record, { format: params.format ?? "full", maxTextBytes })}${parseWarning}`;
				return {
					content: [{ type: "text", text: truncateByBytes(text, MAX_TOOL_OUTPUT_BYTES).text }],
					details: { path: loaded.path, record: summarizeDetails(record, loaded.filteredRecent.indexOf(record) + 1), parseErrors: loaded.parseErrors },
				};
			}

			const records = loaded.filteredRecent.slice(0, limit);
			const header =
				params.action === "search"
					? `Dome search results (${records.length}/${loaded.filteredRecent.length} matched, ${loaded.records.length} total) from ${loaded.path}`
					: `Recent Dome contexts (${records.length}/${loaded.records.length}) from ${loaded.path}`;
			const body = formatList(records, { includeText: params.includeText, maxTextBytes });
			const hint = records.length
				? "\n\nUse action=get with the shown index (1 = newest in this filtered result) or id to fetch full context."
				: "";
			const text = truncateByBytes(`${header}\n\n${body}${hint}${parseWarning}`, MAX_TOOL_OUTPUT_BYTES).text;
			return {
				content: [{ type: "text", text }],
				details: {
					path: loaded.path,
					count: loaded.records.length,
					matched: loaded.filteredRecent.length,
					returned: records.length,
					records: records.map((record, i) => summarizeDetails(record, i + 1)),
					parseErrors: loaded.parseErrors,
				},
			};
		},
	});
}
