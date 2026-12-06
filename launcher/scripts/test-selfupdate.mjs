// Checks the update downloader against a local HTTP server: resume after a drop, a server without Range,
// a stall, a missing file and a wrong checksum. Run after `npm run build`: node scripts/test-selfupdate.mjs
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { downloadPart, parseManifest, pickDownload } from "../dist-desktop/selfupdate.mjs";

const body = Buffer.alloc(3 * 1024 * 1024 + 123);
for (let i = 0; i < body.length; i++) body[i] = (i * 31 + (i >> 9)) & 255;
const sha512 = createHash("sha512").update(body).digest("hex");
const requests = [];
let mode = "ok";
let calls = 0;

const server = createServer((request, response) => {
  calls++;
  requests.push({ mode, range: request.headers.range });
  if (mode === "missing") { response.writeHead(404); response.end(); return; }
  const match = /^bytes=(\d+)-$/.exec(request.headers.range ?? "");
  const useRange = match && mode !== "no-range";
  const start = useRange ? Number(match[1]) : 0;
  const slice = body.subarray(start);
  response.writeHead(useRange ? 206 : 200, {
    "content-length": slice.length,
    ...(useRange ? { "content-range": `bytes ${start}-${body.length - 1}/${body.length}` } : {}),
  });
  const first = calls === 1;
  if (first && ["drop", "no-range"].includes(mode)) { response.write(slice.subarray(0, 1024 * 1024)); setTimeout(() => response.destroy(), 50); return; }
  if (first && mode === "stall") { response.write(slice.subarray(0, 700 * 1024)); return; }
  response.end(slice);
});
await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
const url = `http://127.0.0.1:${server.address().port}/bundle.zip`;
const dir = mkdtempSync(join(tmpdir(), "selfupdate-test-"));
const options = { stallMs: 400, retryMs: 10, attempts: 4 };

async function run(name, part = { url, sha512, size: body.length }) {
  mode = name; calls = 0; requests.length = 0;
  const file = join(dir, `${name}.zip`);
  const seen = [];
  await downloadPart(fetch, part, file, { ...options, progress: (received, total) => seen.push([received, total]) });
  assert.ok(readFileSync(file).equals(body), `${name}: file content`);
  assert.equal(seen.at(-1)[0], body.length, `${name}: final progress`);
  return seen;
}

try {
  const seen = await run("ok");
  assert.equal(requests.length, 1);
  assert.equal(seen.at(-1)[1], body.length);

  await run("drop");
  assert.equal(requests.length, 2, "drop: one resume");
  assert.match(requests[1].range, /^bytes=\d+-$/, "drop: resumed with Range");
  assert.notEqual(requests[1].range, "bytes=0-");

  await run("no-range");
  assert.equal(requests.length, 2, "no-range: downloaded again");
  assert.ok(requests[1].range, "no-range: asked for a range");

  await run("stall");
  assert.equal(requests.length, 2, "stall: resumed after the stall");
  assert.match(requests[1].range, /^bytes=716800-$/, "stall: resumed from the written bytes");

  mode = "missing"; calls = 0; requests.length = 0;
  const missing = join(dir, "missing.zip");
  await assert.rejects(downloadPart(fetch, { url, sha512 }, missing, options), /404/);
  assert.equal(requests.length, 1, "missing: no retries");
  assert.ok(!existsSync(missing), "missing: file removed");

  mode = "ok"; calls = 0;
  const broken = join(dir, "broken.zip");
  await assert.rejects(downloadPart(fetch, { url, sha512: "0".repeat(128) }, broken, options), /контрольная сумма/);
  assert.ok(!existsSync(broken), "broken: file removed");

  const old = parseManifest(JSON.stringify({ version: "1.7.0", url: "https://example.org/a.zip", sha512 }));
  assert.equal(old.mod, undefined);
  assert.equal(pickDownload(old, "1.8.0").kind, "full", "old manifest: full bundle");
  const manifest = parseManifest(JSON.stringify({ version: "1.8.1", url: "https://example.org/a.zip", sha512, size: 99_000_000,
    launcher: "1.8.0", mod: { url: "https://example.org/mod.zip", sha512, size: 80_000 } }));
  assert.equal(pickDownload(manifest, "1.8.0").kind, "mod", "same launcher: mod only");
  assert.equal(pickDownload(manifest, "1.8.0").part.size, 80_000);
  assert.equal(pickDownload(manifest, "1.7.0").kind, "full", "older launcher: full bundle");
  const badMod = parseManifest(JSON.stringify({ version: "1.8.1", url: "https://example.org/a.zip", sha512,
    launcher: "1.8.0", mod: { url: "http://example.org/mod.zip", sha512 } }));
  assert.equal(pickDownload(badMod, "1.8.0").kind, "full", "broken mod entry: full bundle");
  console.log("selfupdate tests passed");
} finally {
  server.close();
  rmSync(dir, { recursive: true, force: true });
}
