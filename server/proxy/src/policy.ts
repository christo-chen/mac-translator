export const purposes = ["lookup", "chat", "translate", "caption", "document"] as const;
export type Purpose = typeof purposes[number];
export type Code = "rate_limited" | "caption_quota" | "document_quota" | "global_paused" | "bad_request" | "upstream_error";
export class Rejected extends Error {
  constructor(readonly code: Code) { super(code); }
}
export interface Message { role: "system" | "user" | "assistant"; content: string }
export interface Segment { id: string; seconds: number }
export interface Chat { purpose: Purpose; messages: Message[]; caption_segments?: Segment[]; document_token?: string }
export interface Limits { messages: number; bytes: number; output: number }
export interface Price { hit: number; miss: number; output: number } // micro-USD per million tokens
export interface Config {
  rpm: number; seconds: number; documents: number; budget: number; ttl: number; bodyBytes: number;
  limits: Record<Purpose, Limits>; peak: Price; offPeak: Price; holidays: string[];
}
export interface ConfigEnv {
  REQUESTS_PER_MINUTE?: string; CAPTION_SECONDS_PER_DAY?: string; DOCUMENTS_PER_DAY?: string;
  GLOBAL_DAILY_USD?: string; DOCUMENT_TOKEN_TTL_SECONDS?: string; REQUEST_BODY_BYTES?: string;
  PURPOSE_LIMITS_JSON?: string; TOKEN_PRICES_JSON?: string; CHINESE_HOLIDAYS_JSON?: string;
}
export const uuid = (value: unknown): value is string => typeof value === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
export const dayOf = (now: number) => new Date(now).toISOString().slice(0, 10);
export const endOfDay = (now: number) => Date.parse(dayOf(now)) + 86400000;
function number(value: string | undefined, fallback: number, max: number, integer = true): number {
  const parsed = value === undefined ? fallback : Number(value);
  if (!Number.isFinite(parsed) || parsed < 0 || parsed > max || (integer && !Number.isInteger(parsed))) throw new Rejected("upstream_error");
  return parsed;
}
export function config(env: ConfigEnv): Config {
  const limits: Record<Purpose, Limits> = {
    lookup: { messages: 8, bytes: 32768, output: 4096 }, chat: { messages: 64, bytes: 131072, output: 8192 },
    translate: { messages: 4, bytes: 131072, output: 8192 }, caption: { messages: 4, bytes: 196608, output: 8192 },
    document: { messages: 4, bytes: 32768, output: 8192 }
  };
  const overrides = JSON.parse(env.PURPOSE_LIMITS_JSON ?? "{}");
  for (const purpose of purposes) if (overrides[purpose]) {
    for (const key of ["messages", "bytes", "output"] as const) {
      limits[purpose][key] = number(String(overrides[purpose][key] ?? limits[purpose][key]), limits[purpose][key], key === "output" ? 8192 : key === "messages" ? 128 : 262144);
    }
  }
  const prices = JSON.parse(env.TOKEN_PRICES_JSON ?? '{"peak":{"hit":0.006,"miss":0.3,"output":1.2},"offPeak":{"hit":0.003,"miss":0.15,"output":0.6}}');
  const price = (input: Record<string, unknown>): Price => {
    const read = (key: string) => Math.ceil(number(String(input?.[key]), 0, 1000, false) * 1e6);
    return { hit: read("hit"), miss: read("miss"), output: read("output") };
  };
  const holidays = JSON.parse(env.CHINESE_HOLIDAYS_JSON ?? "[]");
  if (!Array.isArray(holidays) || !holidays.every(x => typeof x === "string" && /^\d{4}-\d{2}-\d{2}$/.test(x))) throw new Rejected("upstream_error");
  return {
    rpm: number(env.REQUESTS_PER_MINUTE, 50, 10000), seconds: number(env.CAPTION_SECONDS_PER_DAY, 3600, 86400),
    documents: number(env.DOCUMENTS_PER_DAY, 10, 10000), budget: Math.floor(number(env.GLOBAL_DAILY_USD, 3, 100000, false) * 1e6),
    ttl: number(env.DOCUMENT_TOKEN_TTL_SECONDS, 7200, 86400), bodyBytes: number(env.REQUEST_BODY_BYTES, 262144, 1048576),
    limits, peak: price(prices.peak), offPeak: price(prices.offPeak), holidays
  };
}
export function priceAt(now: number, cfg: Config): Price {
  const date = new Date(now), hour = date.getUTCHours(), weekday = date.getUTCDay();
  return weekday >= 1 && weekday <= 5 && !cfg.holidays.includes(dayOf(now)) && ((hour >= 1 && hour < 4) || (hour >= 6 && hour < 10)) ? cfg.peak : cfg.offPeak;
}
export function cost(hit: number, miss: number, output: number, price: Price): number {
  const sum = BigInt(hit) * BigInt(price.hit) + BigInt(miss) * BigInt(price.miss) + BigInt(output) * BigInt(price.output);
  return Number((sum + 999999n) / 1000000n);
}
export function reservation(purpose: Purpose, cfg: Config): number {
  // Full official 1M-token context upper bound: no speculative client-side token estimates.
  return cost(0, 1048576, cfg.limits[purpose].output, { hit: 0, miss: Math.max(cfg.peak.hit, cfg.peak.miss, cfg.offPeak.hit, cfg.offPeak.miss), output: Math.max(cfg.peak.output, cfg.offPeak.output) });
}
export function chatBody(value: unknown, cfg: Config): Chat {
  if (!value || typeof value !== "object") throw new Rejected("bad_request");
  const input = value as Record<string, unknown>, purpose = input.purpose as Purpose;
  if (!purposes.includes(purpose)) throw new Rejected("bad_request");
  const messages = input.messages;
  if (!Array.isArray(messages) || !messages.length || messages.length > cfg.limits[purpose].messages) throw new Rejected("bad_request");
  let bytes = 0;
  const clean: Message[] = messages.map(message => {
    if (!message || !["system", "user", "assistant"].includes(message.role) || typeof message.content !== "string") throw new Rejected("bad_request");
    bytes += new TextEncoder().encode(message.content).length;
    return { role: message.role, content: message.content };
  });
  if (bytes === 0 || bytes > cfg.limits[purpose].bytes) throw new Rejected("bad_request");
  const result: Chat = { purpose, messages: clean };
  if (purpose === "document") {
    if (!uuid(input.document_token)) throw new Rejected("bad_request");
    result.document_token = input.document_token;
  }
  if (purpose === "caption") {
    if (!Array.isArray(input.caption_segments) || !input.caption_segments.length || input.caption_segments.length > 64) throw new Rejected("bad_request");
    const seen = new Set<string>();
    result.caption_segments = input.caption_segments.map(segment => {
      if (!segment || !uuid(segment.id) || seen.has(segment.id.toLowerCase()) || typeof segment.seconds !== "number" || !Number.isFinite(segment.seconds) || segment.seconds <= 0 || segment.seconds > 3600) throw new Rejected("bad_request");
      seen.add(segment.id.toLowerCase());
      return { id: segment.id.toLowerCase(), seconds: segment.seconds };
    });
  }
  return result;
}
export function upstreamBody(chat: Chat, cfg: Config) {
  return { model: "deepseek-flash", thinking: { type: "disabled" }, stream: true, stream_options: { include_usage: true }, temperature: 0, max_tokens: cfg.limits[chat.purpose].output, messages: chat.messages };
}
export interface Usage { prompt_cache_hit_tokens: number; prompt_cache_miss_tokens: number; completion_tokens: number; prompt_tokens: number }
export class UsageParser {
  private decoder = new TextDecoder(); private pending = ""; private data: string[] = [];
  usage?: Usage; done = false;
  append(bytes: Uint8Array) {
    this.pending += this.decoder.decode(bytes, { stream: true });
    if (this.pending.length > 262144) throw new Rejected("upstream_error");
    let newline: number;
    while ((newline = this.pending.indexOf("\n")) >= 0) {
      const line = this.pending.slice(0, newline).replace(/\r$/, ""); this.pending = this.pending.slice(newline + 1);
      if (!line) this.frame(); else if (line.startsWith("data:")) this.data.push(line.slice(5).trimStart());
    }
  }
  private frame() {
    const payload = this.data.join("\n"); this.data = [];
    if (!payload) return;
    if (payload === "[DONE]") { this.done = true; return; }
    const json = JSON.parse(payload);
    if (json.usage) {
      const u = json.usage;
      for (const field of ["prompt_cache_hit_tokens", "prompt_cache_miss_tokens", "completion_tokens", "prompt_tokens"]) {
        if (!Number.isSafeInteger(u[field]) || u[field] < 0) throw new Rejected("upstream_error");
      }
      if (u.prompt_cache_hit_tokens + u.prompt_cache_miss_tokens !== u.prompt_tokens || u.prompt_tokens > 1048576) throw new Rejected("upstream_error");
      this.usage = u;
    }
  }
}
