import { createInterface } from "node:readline/promises";
import { Writable } from "node:stream";

// Owner-run only. Secret is entered without echo, never passed on argv or persisted.
const base = new URL(process.argv[2] ?? "https://invalid.invalid");
if (base.protocol !== "https:" || base.username || base.password || !process.stdin.isTTY) {
  console.error("请在交互终端运行：node scripts/admin-stats.mjs https://您的服务地址");process.exit(1);
}
const silent = new Writable({ write(_chunk,_encoding,callback) { callback(); } });
const reader = createInterface({ input: process.stdin,output: silent,terminal: true });
process.stdout.write("管理口令（不回显）：");
const secret = await reader.question("");reader.close();process.stdout.write("\n");
try {
  const response = await fetch(new URL("/v1/admin/stats",base),{ headers: { Authorization: "Bearer " + secret },redirect: "error" });
  if (!response.ok) { console.error("统计读取失败，HTTP " + response.status);process.exitCode = 1; }
  else {
    const body = await response.json();
    console.log(JSON.stringify({ day: body.day,total_requests: body.total_requests,spent_usd: body.spent_usd,reserved_usd: body.reserved_usd,rejected_by_code: body.rejected_by_code },null,2));
  }
} catch { console.error("统计读取失败，请检查服务地址和网络。");process.exitCode = 1; }
