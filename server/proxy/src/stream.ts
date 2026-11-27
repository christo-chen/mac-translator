import { type Chat,type Config,type Usage,Rejected,UsageParser,upstreamBody } from "./policy.js";
function reject(code: string): Response { return Response.json({ error: { code } },{ status: 502 }); }
export async function forward(client: Request, chat: Chat, id: string, cfg: Config, admittedAt: number, started: number, env: { DEEPSEEK_API_KEY: string; UPSTREAM?: { fetch(request: Request): Promise<Response> } }, ledger: { finalize(id: string,usage: Usage | undefined,admittedAt: number,completedAt: number): Promise<number | null> }, ctx: { waitUntil(task: Promise<unknown>): void }, metric: (purpose: string,status: number,elapsed: number,usage?: Usage,amount?: number | null) => void): Promise<Response> {
    const controller = new AbortController(), parser = new UsageParser();
    let finalized = false;
    const finish = async (status: number) => {
      if (finalized) return; finalized = true; clearTimeout(timer);
      client.signal.removeEventListener("abort", disconnected);
      let amount: number | null = null;
      try { amount = await ledger.finalize(id, parser.usage, admittedAt, admittedAt + Date.now() - started); } catch { /* Durable reservation remains conservative on storage failure. */ }
      metric(chat.purpose, status, Date.now() - started, parser.usage, amount);
    };
    const disconnected = () => { controller.abort(); ctx.waitUntil(finish(499)); };
    const timer = setTimeout(() => { controller.abort(); ctx.waitUntil(finish(502)); }, 120000);
    client.signal.addEventListener("abort", disconnected, { once: true });
    if (client.signal.aborted) { disconnected(); return reject("upstream_error"); }
    try {
      const upstreamRequest = new Request("https://api.deepseek.com/chat/completions", { method: "POST", headers: { "Authorization": "Bearer " + env.DEEPSEEK_API_KEY, "Content-Type": "application/json", "Accept": "text/event-stream" }, body: JSON.stringify(upstreamBody(chat, cfg)), signal: controller.signal, redirect: "manual" });
      const upstream = env.UPSTREAM ? await env.UPSTREAM.fetch(upstreamRequest) : await fetch(upstreamRequest);
      if (upstream.status !== 200 || !upstream.headers.get("Content-Type")?.toLowerCase().includes("text/event-stream") || !upstream.body) {
        controller.abort(); await upstream.body?.cancel().catch(() => {}); await finish(502); return reject("upstream_error");
      }
      const reader = upstream.body.getReader();
      const stream = new ReadableStream<Uint8Array>({
        pull: async downstream => {
          try {
            const next = await reader.read();
            if (next.done) { await finish(parser.done && parser.usage ? 200 : 502); downstream.close(); return; }
            parser.append(next.value);
            if (parser.usage && parser.usage.completion_tokens > cfg.limits[chat.purpose].output) throw new Rejected("upstream_error");
            if (parser.done && parser.usage) await finish(200);
            downstream.enqueue(next.value);
          } catch { controller.abort(); await reader.cancel().catch(() => {}); await finish(502); downstream.error(new Error("upstream_error")); }
        },
        cancel: async () => { controller.abort(); await finish(499); await reader.cancel().catch(() => {}); }
      });
      return new Response(stream, { headers: { "Content-Type": "text/event-stream; charset=utf-8", "Cache-Control": "no-store" } });
    } catch { controller.abort(); ctx.waitUntil(finish(502)); return reject("upstream_error"); }
  }
