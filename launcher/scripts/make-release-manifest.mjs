// Usage: node scripts/make-release-manifest.mjs <bundle.zip> <public https URL of that zip> [notes]
// Writes latest.json next to the zip. Upload both; point the launcher's update channel at latest.json.
import { createHash } from "node:crypto";
import { readFile, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";

const [zip, url, notes] = process.argv.slice(2);
if (!zip || !url?.startsWith("https://")) {
  console.error("Usage: node scripts/make-release-manifest.mjs <bundle.zip> <https URL of the zip> [notes]");
  process.exit(1);
}
const { version } = JSON.parse(await readFile(new URL("../package.json", import.meta.url), "utf8"));
const sha512 = createHash("sha512").update(await readFile(zip)).digest("hex");
const manifest = { version, url, sha512, ...(notes ? { notes } : {}) };
await writeFile(join(dirname(zip), "latest.json"), JSON.stringify(manifest, null, 2) + "\n");
console.log(JSON.stringify(manifest, null, 2));
