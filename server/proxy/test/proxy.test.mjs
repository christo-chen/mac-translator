import { forward } from "../dist/stream.js";
import { test } from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Miniflare, Log, LogLevel, convertV4MiniflareOptions } from "miniflare";
import { config, chatBody, upstreamBody, purposes, cost, priceAt, reservation, UsageParser } from "../dist/policy.js";

const messages = [{ role: "system", content: "PRIVATE_SYSTEM_FIXTURE" }, { role: "user", content: "PRIVATE_USER_FIXTURE" }];
const encoder = new TextEncoder();
const frame = object => "data: " + JSON.stringify(object) + "\n\n";
const usage = { prompt_cache_hit_tokens: 100, prompt_cache_miss_tokens: 200, prompt_tokens: 300, completion_tokens: 50 };
const sse = frame({ choices: [{ index: 0, delta: { content: "PRIVATE_REPLY_FIXTURE" }, finish_reason: null }], usage: null }) + frame({ choices: [{ index: 0, delta: {}, finish_reason: "stop" }], usage }) + "data: [DONE]\n\n";
async function fixture(overrides = {}) {
  const directory = await mkdtemp(join(tmpdir(), "Task17Proxy-"));
  const state = { now: Date.UTC(2026, 11, 7, 12), requests: [], logs: [], upstream: null, canceled: false };
  const mf = new Miniflare(convertV4MiniflareOptions({
    modules: ["worker", "policy", "stream"].map(name => ({ type: "ESModule", path: new URL("../dist/" + name + ".js", import.meta.url).pathname })),
    compatibilityDate: "2026-11-27", durableObjects: { QUOTA: { className: "QuotaLedger", useSQLite: true } }, durableObjectsPersist: directory,
    bindings: { DEEPSEEK_API_KEY: "fake-upstream-secret", ADMIN_SECRET: "fake-admin-secret", ...overrides },
    serviceBindings: {
      CLOCK: () => new Response(String(state.now)),
      UPSTREAM: async request => {
        state.requests.push({ headers: [...request.headers], body: await request.json() });
        return state.upstream ? state.upstream(request) : new Response(sse, { headers: { "Content-Type": "text/event-stream" } });
      }
    },
    outboundService: () => { throw new Error("external network forbidden in tests"); },
    log: new Log(LogLevel.ERROR), handleStructuredLogs: entry => state.logs.push(entry)
  }));
  await mf.ready;
  const device = randomUUID();
  const send = (path, body, id = device, extra = {}, signal) => mf.dispatchFetch("https://proxy.invalid" + path, { method: body === undefined ? "GET" : "POST", headers: { "X-Device-ID": id, "Content-Type": "application/json", ...extra }, body: body === undefined ? undefined : JSON.stringify(body), signal });
  const chat = (purpose = "lookup", extra = {}, id = device, signal) => send("/v1/chat", { purpose, messages, ...extra }, id, {}, signal);
  const stats = async () => (await send("/v1/admin/stats", undefined, device, { Authorization: "Bearer fake-admin-secret" })).json();
  const close = async () => { await mf.dispose(); await rm(directory, { recursive: true, force: true }); };
  return { state, mf, device, send, chat, stats, close };
}
async function code(response, expected) { assert.equal((await response.json()).error.code, expected); }

test("purpose parameters, roles and UTF-8 limits are fixed centrally", () => {
  const cfg = config({});
  for (const purpose of purposes) {
    const extras = purpose === "document" ? { document_token: randomUUID() } : purpose === "caption" ? { caption_segments: [{ id: randomUUID(), seconds: 10 }] } : {};
    const body = chatBody({ purpose, messages, model: "attacker-model", temperature: 2, thinking: { type: "enabled" }, max_tokens: 999999, ...extras }, cfg);
    const fixed = upstreamBody(body, cfg);
    assert.equal(fixed.model, "deepseek-flash"); assert.equal(fixed.temperature, 0); assert.equal(fixed.thinking.type, "disabled");
    assert.equal(fixed.max_tokens, cfg.limits[purpose].output); assert.deepEqual(fixed.messages, messages); assert.equal(fixed.stream_options.include_usage, true);
    assert.throws(() => chatBody({ purpose, messages: Array(cfg.limits[purpose].messages + 1).fill(messages[0]), ...extras }, cfg));
    assert.throws(() => chatBody({ purpose, messages: [{ role: "user", content: "中".repeat(cfg.limits[purpose].bytes) }], ...extras }, cfg));
  }
  for (const invalid of [{ purpose: "other", messages }, { purpose: "lookup", messages: [{ role: "tool", content: "x" }] }, { purpose: "caption", messages, caption_segments: [{ id: randomUUID(), seconds: -1 }] }]) assert.throws(() => chatBody(invalid, cfg));
});
test("integer billing includes cache hits and peak/off-peak holiday boundaries", () => {
  const cfg = config({});
  assert.equal(cost(1e6, 1e6, 1e6, cfg.peak), 1506000);
  assert.equal(cost(1e6, 1e6, 1e6, cfg.offPeak), 753000);
  assert.equal(cost(1, 0, 0, cfg.peak), 1);
  const inverted = config({ TOKEN_PRICES_JSON: '{"peak":{"hit":0.6,"miss":0.3,"output":1.2},"offPeak":{"hit":0.003,"miss":0.15,"output":0.6}}' });
  assert.ok(reservation("lookup", inverted) >= cost(1048576, 0, inverted.limits.lookup.output, inverted.peak));
  assert.deepEqual(priceAt(Date.UTC(2026, 11, 7, 1), cfg), cfg.peak);
  assert.deepEqual(priceAt(Date.UTC(2026, 11, 7, 4), cfg), cfg.offPeak);
  assert.deepEqual(priceAt(Date.UTC(2026, 11, 6, 1), cfg), cfg.offPeak);
  const holiday = config({ CHINESE_HOLIDAYS_JSON: '["2026-12-07"]' });
  assert.deepEqual(priceAt(Date.UTC(2026, 11, 7, 1), holiday), holiday.offPeak);
});
test("usage parser handles split bytes, CRLF and current final-content usage", () => {
  const parser = new UsageParser();
  for (const byte of encoder.encode(sse.replaceAll("\n", "\r\n"))) parser.append(new Uint8Array([byte]));
  assert.deepEqual(parser.usage, usage); assert.equal(parser.done, true);
});
test("SQLite admission, quotas, streaming and privacy", async t => {
  const f = await fixture(); t.after(f.close);
  await t.test("SSE bytes are unchanged; only server secret and fixed parameters reach upstream", async () => {
    const response = await f.chat("chat", { model: "bad", temperature: 2 });
    assert.equal(await response.text(), sse); assert.equal(response.headers.get("Access-Control-Allow-Origin"), null);
    assert.equal(f.state.requests[0].body.model, "deepseek-flash");
    assert.equal(new Headers(f.state.requests[0].headers).get("Authorization"), "Bearer fake-upstream-secret");
    const stats = await f.stats(); assert.equal(stats.spent_usd, cost(100, 200, 50, config({}).offPeak) / 1e6); assert.equal(stats.reserved_usd, 0);
    const quota = await (await f.send("/v1/quota")).json(); assert.equal(quota.caption_seconds, 3600); assert.equal(quota.document_count, 10); assert.equal("spent_usd" in quota, false);
  });
  await t.test("50 requests including quota/start share one fixed minute window", async () => {
    f.state.now += 60000;
    const responses = await Promise.all(Array.from({ length: 51 }, () => f.send("/v1/quota")));
    assert.equal(responses.filter(r => r.status === 200).length, 50);
    await code(responses.find(r => r.status === 429), "rate_limited");
    f.state.now += 60000; assert.equal((await f.send("/v1/quota")).status, 200);
  });
  await t.test("3600 seconds, same-sentence retries and fresh UTC day", async () => {
    f.state.now += 86400000;
    const id = randomUUID(), caption_segments = [{ id, seconds: 3600 }];
    assert.equal(await (await f.chat("caption", { caption_segments })).text(), sse);
    await (await f.chat("caption", { caption_segments })).text();
    await code(await f.chat("caption", { caption_segments: [{ id: randomUUID(), seconds: 0.01 }] }), "caption_quota");
    const quota = await (await f.send("/v1/quota")).json(); assert.equal(quota.caption_seconds, 0);
    f.state.now += 86400000;
    await (await f.chat("caption", { caption_segments: [{ id: randomUUID(), seconds: 1 }] })).text();
    assert.equal((await (await f.send("/v1/quota")).json()).caption_seconds, 3599);
  });
  await t.test("10 document sessions; renewals do not consume another slot; tokens bind device/day", async () => {
    f.state.now += 86400000;
    const id = randomUUID(), first = await (await f.send("/v1/document/start", { document_id: id })).json();
    const again = await (await f.send("/v1/document/start", { document_id: id })).json(); assert.equal(first.document_token, again.document_token);
    for (let i = 1; i < 10; i++) assert.equal((await f.send("/v1/document/start", { document_id: randomUUID() })).status, 200);
    await code(await f.send("/v1/document/start", { document_id: randomUUID() }), "document_quota");
    await (await f.chat("document", { document_token: first.document_token })).text();
    await code(await f.chat("document", { document_token: first.document_token }, randomUUID()), "bad_request");
    f.state.now += 7200001;
    await code(await f.chat("document", { document_token: first.document_token }), "bad_request");
    const renewed = await (await f.send("/v1/document/start", { document_id: id })).json(); assert.notEqual(first.document_token, renewed.document_token);
    assert.equal((await (await f.send("/v1/quota")).json()).document_count, 0);
    f.state.now += 86400000;
    await code(await f.chat("document", { document_token: renewed.document_token }), "bad_request");
    assert.equal((await f.send("/v1/document/start", { document_id: id })).status, 200);
  });
  await t.test("unknown paths/methods, invalid devices/JSON/large bodies and upstream errors", async () => {
    f.state.now += 86400000;
    await code(await f.send("/unknown"), "bad_request"); await code(await f.send("/v1/quota", {}), "bad_request");
    await code(await f.chat("other"), "bad_request"); await code(await f.send("/v1/quota", undefined, "invalid"), "bad_request");
    await code(await f.chat("lookup", { messages: [{ role: "user", content: "a".repeat(300000) }] }), "bad_request");
    f.state.upstream = () => new Response("PRIVATE_UPSTREAM_ERROR", { status: 500 });
    await code(await f.chat(), "upstream_error"); f.state.upstream = null;
    const denied = await f.send("/v1/admin/stats"); assert.equal(denied.status, 403);
  });
  await t.test("logs never contain prompts, output, UUIDs or credentials", async () => {
    const logs = JSON.stringify(f.state.logs);
    for (const privateValue of ["PRIVATE_SYSTEM_FIXTURE", "PRIVATE_USER_FIXTURE", "PRIVATE_REPLY_FIXTURE", "PRIVATE_UPSTREAM_ERROR", "fake-upstream-secret", "fake-admin-secret", f.device]) assert.equal(logs.includes(privateValue), false, "private field in logs");
  });
});
test("global budget reserves atomically, survives missing usage and resets by UTC admission day", async t => {
  const f = await fixture({ GLOBAL_DAILY_USD: "0.5" }); t.after(f.close);
  let release;
  f.state.upstream = () => new Response(new ReadableStream({ start(controller) { controller.enqueue(encoder.encode(": ping\n\n")); release = () => { controller.enqueue(encoder.encode(sse)); controller.close(); }; } }), { headers: { "Content-Type": "text/event-stream" } });
  const first = await f.chat();
  await code(await f.chat("lookup", {}, randomUUID()), "global_paused");
  assert.equal((await f.stats()).reserved_usd, reservation("lookup", config({})) / 1e6);
  release(); assert.equal(await first.text(), ": ping\n\n" + sse);
  f.state.upstream = () => new Response("data: [DONE]\n\n", { headers: { "Content-Type": "text/event-stream" } });
  await (await f.chat()).text(); assert.ok((await f.stats()).reserved_usd > 0);
  await code(await f.chat(), "global_paused");
  f.state.now += 86400000; f.state.upstream = null;
  assert.equal(await (await f.chat()).text(), sse); assert.equal((await f.stats()).reserved_usd, 0);
});
test("production stream cancels fake upstream for both request abort and body cancellation", async () => {
  for (const abortRequest of [true,false]) {
    const abort = new AbortController(),client = new Request("https://proxy.invalid/v1/chat",{ signal: abort.signal });
    let canceled = false,signal,settlements = 0;const pending = [];
    const upstream = { fetch: async request => {
      signal = request.signal;
      request.signal.addEventListener("abort",() => { canceled = true; });
      return new Response(new ReadableStream({ start(c) { c.enqueue(encoder.encode(frame({ choices: [{ delta: { content: "partial" },index: 0 }] }))); },cancel() { canceled = true; } }),{ headers: { "Content-Type": "text/event-stream" } });
    } };
    const ledger = { finalize: async (_id,usage) => { settlements++;assert.equal(usage,undefined);return null; } };
    const response = await forward(client,{ purpose: "lookup",messages },"fixture",config({}),Date.now(),Date.now(),{ DEEPSEEK_API_KEY: "fake",UPSTREAM: upstream },ledger,{ waitUntil: task => pending.push(task) },() => {});
    const reader = response.body.getReader();await reader.read();
    if (abortRequest) abort.abort();
    await reader.cancel();await Promise.all(pending);
    assert.equal(canceled,true);assert.equal(signal.aborted,true);assert.equal(settlements,1);
  }
});
test("zero budget disables free AI; administrative statistics default off", async t => {
  const f = await fixture({ GLOBAL_DAILY_USD: "0", ADMIN_SECRET: "" }); t.after(f.close);
  await code(await f.chat(), "global_paused");
  assert.equal((await (await f.send("/v1/quota")).json()).global_paused, true);
  assert.equal((await f.send("/v1/admin/stats")).status, 404); assert.equal(f.state.requests.length, 0);
});

test("three-dollar global cap is shared by devices and enforced before forwarding",async t => {
  const tariff = JSON.stringify({ peak:{hit:0,miss:0.953674,output:0},offPeak:{hit:0,miss:0.953674,output:0} });
  const f = await fixture({ TOKEN_PRICES_JSON:tariff });t.after(f.close);
  const full = { prompt_cache_hit_tokens:0,prompt_cache_miss_tokens:1048576,prompt_tokens:1048576,completion_tokens:0 };
  f.state.upstream = () => new Response(frame({choices:[{index:0,delta:{content:"x"},finish_reason:"stop"}],usage:full})+"data: [DONE]\n\n",{headers:{"Content-Type":"text/event-stream"}});
  for(let i=0;i<3;i++)assert.equal((await (await f.chat("lookup",{},randomUUID())).text()).includes("[DONE]"),true);
  await code(await f.chat("lookup",{},randomUUID()),"global_paused");assert.equal((await f.stats()).spent_usd,3);assert.equal(f.state.requests.length,3);
  f.state.now+=86400000;assert.equal((await f.chat()).status,200);
});
