import { mkdir, readFile, writeFile } from "node:fs/promises";
import { join, resolve } from "node:path";

const { version } = JSON.parse(await readFile(new URL("../package.json", import.meta.url), "utf8"));
const output = resolve(process.argv[2] ?? "dist-updates");
await mkdir(output, { recursive: true });
await writeFile(join(output, "latest.yml"), `version: ${version}\n`, "utf8");
