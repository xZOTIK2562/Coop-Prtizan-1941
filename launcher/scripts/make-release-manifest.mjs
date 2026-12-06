// Writes latest.json for a release next to the bundle zip. Upload it together with both archives.
//
// node scripts/make-release-manifest.mjs <bundle.zip> <https URL of the bundle> [--mod <mod.zip> <https URL of the mod zip>]
//   [--version X.Y.Z] [--notes "text"]
//
// The bundle holds "Партизаны 1941.exe", latest.yml and Coop\. The mod zip holds only latest.yml and Coop\: launchers
// whose own version is at least the one in package.json (the exe in the bundle) download only it.
// --version is the release version (latest.yml in both archives); it defaults to the launcher version. A release that
// changes only Coop keeps package.json as it is and passes a newer --version. The third plain argument is still taken
// as notes, as in older releases.
import { createHash } from "node:crypto";
import { readFile, stat, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";

const usage = 'Usage: node scripts/make-release-manifest.mjs <bundle.zip> <https URL> [--mod <mod.zip> <https URL>] [--version X.Y.Z] [--notes "text"]';
const args = process.argv.slice(2);
const plain = [];
let mod, version, notes;
for (let i = 0; i < args.length; i++) {
  if (args[i] === "--mod") { mod = { zip: args[++i], url: args[++i] }; }
  else if (args[i] === "--version") version = args[++i];
  else if (args[i] === "--notes") notes = args[++i];
  else plain.push(args[i]);
}
const [zip, url] = plain;
notes ??= plain[2];
const semverish = /^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/;
if (!zip || !url?.startsWith("https://") || (mod && (!mod.zip || !mod.url?.startsWith("https://"))) || (version && !semverish.test(version))) {
  console.error(usage);
  process.exit(1);
}
const { version: launcher } = JSON.parse(await readFile(new URL("../package.json", import.meta.url), "utf8"));
const part = async (file, address) => ({
  url: address,
  sha512: createHash("sha512").update(await readFile(file)).digest("hex"),
  size: (await stat(file)).size,
});
const manifest = {
  version: version ?? launcher,
  ...(await part(zip, url)),
  ...(mod ? { launcher, mod: await part(mod.zip, mod.url) } : {}),
  ...(notes ? { notes } : {}),
};
await writeFile(join(dirname(zip), "latest.json"), JSON.stringify(manifest, null, 2) + "\n");
console.log(JSON.stringify(manifest, null, 2));
