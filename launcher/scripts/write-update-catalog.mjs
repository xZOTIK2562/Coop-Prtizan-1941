// node scripts/write-update-catalog.mjs [folder] [version]: writes latest.yml with the launcher version from
// package.json, or with the given release version for a release that changes only the Coop folder.
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { join, resolve } from "node:path";

const { version: launcher } = JSON.parse(await readFile(new URL("../package.json", import.meta.url), "utf8"));
const version = process.argv[3] ?? launcher;
if (!/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/.test(version)) { console.error("Версия должна быть вида X.Y.Z."); process.exit(1); }
const output = resolve(process.argv[2] ?? "dist-updates");
await mkdir(output, { recursive: true });
await writeFile(join(output, "latest.yml"), `version: ${version}\n`, "utf8");
