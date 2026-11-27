import { forward } from "./stream.js";
import { DurableObject } from "cloudflare:workers";
import { type Chat, type Code, type Config, type ConfigEnv, type Usage, Rejected, UsageParser, chatBody, config, cost, dayOf, endOfDay, priceAt, reservation, upstreamBody, uuid } from "./policy.js";

interface Env extends ConfigEnv {
  QUOTA: DurableObjectNamespace<QuotaLedger>;
  DEEPSEEK_API_KEY: string;
  ADMIN_SECRET?: string;
  // Local tests supply service bindings, never real credentials or external requests.
  UPSTREAM?: Fetcher;
  CLOCK?: Fetcher;
}
const statuses: Record<Code, number> = { bad_request: 400, rate_limited: 429, caption_quota: 429, document_quota: 429, global_paused: 503, upstream_error: 502 };
function json(value: unknown, status = 200): Response { return Response.json(value, { status, headers: { "Cache-Control": "no-store" } }); }
function reject(code: Code, status = statuses[code]): Response { return json({ error: { code } }, status); }
interface Admission { error?: Code; id?: string; token?: string; expires?: number; quota?: { caption_seconds: number; document_count: number; global_paused: boolean } }
async function readBody(request: Request, maximum: number): Promise<unknown> {
  if (!request.headers.get("Content-Type")?.toLowerCase().startsWith("application/json") || !request.body) throw new Rejected("bad_request");
  const length = request.headers.get("Content-Length");
  if (length && Number(length) > maximum) throw new Rejected("bad_request");
  const reader = request.body.getReader(), chunks: Uint8Array[] = [];
  let bytes = 0;
  try {
    while (true) {
      const item = await reader.read(); if (item.done) break;
      bytes += item.value.length;
      if (bytes > maximum) throw new Rejected("bad_request");
      chunks.push(item.value);
    }
  } catch { await reader.cancel().catch(() => {}); throw new Rejected("bad_request"); }
  const buffer = new Uint8Array(bytes); let offset = 0;
  for (const chunk of chunks) { buffer.set(chunk, offset); offset += chunk.length; }
  try { return JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(buffer)); } catch { throw new Rejected("bad_request"); }
}
export class QuotaLedger extends DurableObject<Env> {
  private cleanupMinute = -1;
  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    ctx.storage.sql.exec(`
      CREATE TABLE IF NOT EXISTS days(day TEXT PRIMARY KEY, spent INTEGER NOT NULL DEFAULT 0, reserved INTEGER NOT NULL DEFAULT 0, requests INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE IF NOT EXISTS devices(device TEXT,day TEXT,seconds_ms INTEGER NOT NULL DEFAULT 0,documents INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(device,day));
      CREATE TABLE IF NOT EXISTS rates(device TEXT,minute INTEGER,count INTEGER,PRIMARY KEY(device,minute));
      CREATE TABLE IF NOT EXISTS documents(device TEXT,day TEXT,id TEXT,token TEXT,expires INTEGER,PRIMARY KEY(device,day,id));
      CREATE INDEX IF NOT EXISTS document_token ON documents(device,day,token);
      CREATE TABLE IF NOT EXISTS captions(device TEXT,day TEXT,id TEXT,seconds_ms INTEGER,PRIMARY KEY(device,day,id));
      CREATE TABLE IF NOT EXISTS pending(id TEXT PRIMARY KEY,day TEXT,amount INTEGER,settled INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE IF NOT EXISTS rejections(day TEXT,code TEXT,count INTEGER,PRIMARY KEY(day,code));
    `);
  }
  private row(sql: string, ...values: SqlStorageValue[]) { return this.ctx.storage.sql.exec(sql, ...values).toArray()[0]; }
  private refusal(day: string, code: Code): Admission {
    this.ctx.storage.sql.exec("INSERT INTO rejections VALUES (?,?,1) ON CONFLICT(day,code) DO UPDATE SET count=count+1", day, code);
    return { error: code };
  }
  private admit(device: string | undefined, operation: "quota" | "start" | "chat" | "reject", now: number, cfg: Config, body?: Chat, documentID?: string, error: Code = "bad_request"): Admission {
    const day = dayOf(now), minute = Math.floor(now / 60000), sql = this.ctx.storage.sql;
    return this.ctx.storage.transactionSync(() => {
      if (this.cleanupMinute !== minute) {
        sql.exec("DELETE FROM rates WHERE minute<?", minute - 2);
        const cutoff = dayOf(now - 7 * 86400000);
        for (const table of ["devices", "documents", "captions", "pending"]) sql.exec(`DELETE FROM ${table} WHERE day<?`, cutoff);
        for (const table of ["days", "rejections"]) sql.exec(`DELETE FROM ${table} WHERE day<?`, dayOf(now - 30 * 86400000));
        this.cleanupMinute = minute;
      }
      sql.exec("INSERT INTO days(day,requests) VALUES (?,1) ON CONFLICT(day) DO UPDATE SET requests=requests+1", day);
      if (device) {
        sql.exec("INSERT INTO rates VALUES (?,?,1) ON CONFLICT(device,minute) DO UPDATE SET count=count+1", device, minute);
        if (Number(this.row("SELECT count FROM rates WHERE device=? AND minute=?", device, minute)?.count) > cfg.rpm) return this.refusal(day, "rate_limited");
      }
      if (operation === "reject" || !device) return this.refusal(day, error);
      const daily = this.row("SELECT * FROM days WHERE day=?", day)!;
      const used = this.row("SELECT * FROM devices WHERE device=? AND day=?", device, day);
      const remaining = cfg.budget - Number(daily.spent) - Number(daily.reserved);
      if (operation === "quota") return { quota: { caption_seconds: Math.max(0, cfg.seconds - Number(used?.seconds_ms ?? 0) / 1000), document_count: Math.max(0, cfg.documents - Number(used?.documents ?? 0)), global_paused: cfg.budget === 0 || remaining < reservation("lookup", cfg) } };
      if (remaining < reservation(operation === "start" ? "document" : body!.purpose, cfg) || cfg.budget === 0) return this.refusal(day, "global_paused");
      if (operation === "start") {
        const previous = this.row("SELECT * FROM documents WHERE device=? AND day=? AND id=?", device, day, documentID!);
        if (!previous && Number(used?.documents ?? 0) >= cfg.documents) return this.refusal(day, "document_quota");
        if (previous && Number(previous.expires) > now) return { token: String(previous.token), expires: Number(previous.expires) };
        const token = crypto.randomUUID(), expires = Math.min(endOfDay(now), now + cfg.ttl * 1000);
        sql.exec("INSERT INTO documents VALUES (?,?,?,?,?) ON CONFLICT(device,day,id) DO UPDATE SET token=excluded.token,expires=excluded.expires", device, day, documentID!, token, expires);
        if (!previous) sql.exec("INSERT INTO devices(device,day,documents) VALUES (?,?,1) ON CONFLICT(device,day) DO UPDATE SET documents=documents+1", device, day);
        return { token, expires };
      }
      if (body!.purpose === "document" && !this.row("SELECT id FROM documents WHERE device=? AND day=? AND token=? AND expires>?", device, day, body!.document_token!, now)) return this.refusal(day, "bad_request");
      if (body!.purpose === "caption") {
        let added = 0; const newSegments: { id: string; ms: number }[] = [];
        for (const segment of body!.caption_segments!) {
          const ms = Math.ceil(segment.seconds * 1000), previous = this.row("SELECT seconds_ms FROM captions WHERE device=? AND day=? AND id=?", device, day, segment.id);
          if (previous && Number(previous.seconds_ms) !== ms) return this.refusal(day, "bad_request");
          if (!previous) { added += ms; newSegments.push({ id: segment.id, ms }); }
        }
        if (Number(used?.seconds_ms ?? 0) + added > cfg.seconds * 1000) return this.refusal(day, "caption_quota");
        for (const segment of newSegments) sql.exec("INSERT INTO captions VALUES (?,?,?,?)", device, day, segment.id, segment.ms);
        sql.exec("INSERT INTO devices(device,day,seconds_ms) VALUES (?,?,?) ON CONFLICT(device,day) DO UPDATE SET seconds_ms=seconds_ms+excluded.seconds_ms", device, day, added);
      }
      const id = crypto.randomUUID(), amount = reservation(body!.purpose, cfg);
      sql.exec("INSERT INTO pending(id,day,amount) VALUES (?,?,?)", id, day, amount);
      sql.exec("UPDATE days SET reserved=reserved+? WHERE day=?", amount, day);
      return { id };
    });
  }
  private settle(id: string, usage: Usage | undefined, cfg: Config, admittedAt: number, completedAt: number): number | null {
    return this.ctx.storage.transactionSync(() => {
      const row = this.row("SELECT * FROM pending WHERE id=? AND settled=0", id);
      if (!row) return null;
      this.ctx.storage.sql.exec("UPDATE pending SET settled=1 WHERE id=?", id);
      if (!usage) return null; // Unknown cost stays reserved through the admission UTC day.
      const first = priceAt(admittedAt, cfg), last = priceAt(completedAt, cfg);
      const price = { hit: Math.max(first.hit, last.hit), miss: Math.max(first.miss, last.miss), output: Math.max(first.output, last.output) };
      const amount = cost(usage.prompt_cache_hit_tokens, usage.prompt_cache_miss_tokens, usage.completion_tokens, price);
      this.ctx.storage.sql.exec("UPDATE days SET reserved=reserved-?,spent=spent+? WHERE day=?", Number(row.amount), amount, String(row.day));
      return amount;
    });
  }
  private metric(purpose: string, status: number, elapsed: number, usage?: Usage, amount: number | null = null) {
    console.log(JSON.stringify({ purpose, status, elapsed_ms: Math.max(0, elapsed), input_hit_tokens: usage?.prompt_cache_hit_tokens ?? null, input_miss_tokens: usage?.prompt_cache_miss_tokens ?? null, output_tokens: usage?.completion_tokens ?? null, usd: amount === null ? null : amount / 1e6 }));
  }
  private async now(): Promise<number> { return this.env.CLOCK ? Number(await (await this.env.CLOCK.fetch("https://clock.invalid/")).text()) : Date.now(); }
  async fetch(request: Request): Promise<Response> {
    const started = Date.now(), now = await this.now();
    let purpose = "unknown", admission: Admission | undefined;
    try {
      const cfg = config(this.env), path = new URL(request.url).pathname;
      if (path === "/v1/admin/stats") {
        if (request.method !== "GET" || !this.env.ADMIN_SECRET) return reject("bad_request", 404);
        const encode = new TextEncoder();
        const a = new Uint8Array(await crypto.subtle.digest("SHA-256", encode.encode(request.headers.get("Authorization") ?? "")));
        const b = new Uint8Array(await crypto.subtle.digest("SHA-256", encode.encode("Bearer " + this.env.ADMIN_SECRET)));
        if (a.reduce((difference, byte, index) => difference | byte ^ b[index], 0) !== 0) return reject("bad_request", 403);
        const day = dayOf(now), daily = this.row("SELECT * FROM days WHERE day=?", day);
        return json({ day, total_requests: Number(daily?.requests ?? 0), spent_usd: Number(daily?.spent ?? 0) / 1e6, reserved_usd: Number(daily?.reserved ?? 0) / 1e6, rejected_by_code: Object.fromEntries(this.ctx.storage.sql.exec("SELECT code,count FROM rejections WHERE day=?", day).toArray().map(row => [row.code, row.count])) });
      }
      const rawDevice = request.headers.get("X-Device-ID"), device = uuid(rawDevice) ? rawDevice.toLowerCase() : undefined;
      let operation: "quota" | "start" | "chat" = "chat", body: Chat | undefined, documentID: string | undefined;
      try {
        if (!device) throw new Rejected("bad_request");
        if (path === "/v1/quota" && request.method === "GET") { operation = "quota"; purpose = "quota"; }
        else if (path === "/v1/document/start" && request.method === "POST") {
          operation = "start"; purpose = "document";
          const input = await readBody(request, cfg.bodyBytes) as Record<string, unknown>;
          if (!uuid(input?.document_id)) throw new Rejected("bad_request");
          documentID = input.document_id.toLowerCase();
        } else throw new Rejected("bad_request");
      } catch (error) {
        const code = error instanceof Rejected ? error.code : "bad_request";
        const refused = this.admit(device, "reject", now, cfg, undefined, undefined, code);
        const result = reject(refused.error!); this.metric(purpose, result.status, Date.now() - started); return result;
      }
      admission = this.admit(device, operation, now, cfg, body, documentID);
      if (admission.error) { const result = reject(admission.error); this.metric(purpose, result.status, Date.now() - started); return result; }
      if (admission.quota) { this.metric(purpose, 200, Date.now() - started); return json(admission.quota); }
      if (admission.token) { this.metric(purpose, 200, Date.now() - started); return json({ document_token: admission.token, expires_at: admission.expires! / 1000 }); }
      return reject("bad_request");
    } catch {
      this.metric(purpose, 502, Date.now() - started); return reject("upstream_error");
    }
  }
  reserve(device: string,body: Omit<Chat,"messages">,now: number): Admission {
    return this.admit(device,"chat",now,config(this.env),{ ...body,messages: [] });
  }
  finalize(id: string,usage: Usage | undefined,admittedAt: number,completedAt: number): number | null {
    return this.settle(id,usage,config(this.env),admittedAt,completedAt);
  }
  refuse(device: string | undefined,code: Code,now: number): Admission {
    return this.admit(device,"reject",now,config(this.env),undefined,undefined,code);
  }
}

function metric(purpose: string,status: number,elapsed: number,usage?: Usage,amount: number | null = null) {
  console.log(JSON.stringify({ purpose,status,elapsed_ms: Math.max(0,elapsed),input_hit_tokens: usage?.prompt_cache_hit_tokens ?? null,input_miss_tokens: usage?.prompt_cache_miss_tokens ?? null,output_tokens: usage?.completion_tokens ?? null,usd: amount === null ? null : amount / 1e6 }));
}
export default {
  async fetch(request: Request,env: Env,ctx: ExecutionContext): Promise<Response> {
    const started = Date.now(),ledger = env.QUOTA.get(env.QUOTA.idFromName("global"));
    if (new URL(request.url).pathname !== "/v1/chat" || request.method !== "POST") {
      try { return await ledger.fetch(request); } catch { return reject("upstream_error"); }
    }
    let device: string | undefined,now = Date.now(),purpose = "unknown";
    try {
      now = env.CLOCK ? Number(await (await env.CLOCK.fetch("https://clock.invalid/")).text()) : Date.now();
      const cfg = config(env),raw = request.headers.get("X-Device-ID");device = uuid(raw) ? raw.toLowerCase() : undefined;
      if (!device) throw new Rejected("bad_request");
      const chat = chatBody(await readBody(request,cfg.bodyBytes),cfg);purpose = chat.purpose;
      if (!env.DEEPSEEK_API_KEY) throw new Rejected("upstream_error");
      const { purpose: kind,caption_segments,document_token } = chat;
      const admission = await ledger.reserve(device,{ purpose: kind,caption_segments,document_token },now);
      if (admission.error) { metric(purpose,statuses[admission.error],Date.now()-started);return reject(admission.error); }
      return await forward(request,chat,admission.id!,cfg,now,started,env,ledger,ctx,metric);
    } catch (error) {
      const code = error instanceof Rejected ? error.code : "upstream_error";
      try { const admission = await ledger.refuse(device,code,now);const result = reject(admission.error!);metric(purpose,result.status,Date.now()-started);return result; }
      catch { return reject("upstream_error"); }
    }
  }
} satisfies ExportedHandler<Env>;
