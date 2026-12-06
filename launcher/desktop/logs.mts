import { deflateRawSync } from "node:zlib";
import { mkdir, readdir, readFile, rm, stat, writeFile } from "node:fs/promises";
import { basename, dirname, join } from "node:path";

/**
 * "Собрать логи": everything needed to understand a co-op session, in one zip next to the launcher
 * (Logs\Partisans-Coop-logs-<time>.zip) and unpacked in Logs\latest, so it can be sent or read as is.
 * Save games themselves are not copied, only listed.
 */

const fileLimit = 30 * 1024 * 1024;
const totalLimit = 200 * 1024 * 1024;
const keepZips = 10;

export type LogPlan = {
  launcherLogs: string[];        // the launcher's own log files
  appDir: string;                // the folder of the launcher exe (holds Coop\)
  gameDir?: string;              // ...\steamapps\common\Partisans 1941
  localAppData?: string;         // %LOCALAPPDATA%: the game's own profile when it runs without the launcher
  extraMailboxRoots?: string[];  // %PUBLIC%\Partisans1941Coop, C:\Partisans1941Coop
  info: [string, string][];      // versions and paths for info.txt
};

type Source = { name: string; path: string };
type Entry = { name: string; data: Buffer; mtime: Date };

const crcTable = (() => {
  const table = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    table[n] = c >>> 0;
  }
  return table;
})();

export function crc32(data: Buffer) {
  let crc = 0xffffffff;
  for (let i = 0; i < data.length; i++) crc = crcTable[(crc ^ data[i]) & 0xff] ^ (crc >>> 8);
  return (crc ^ 0xffffffff) >>> 0;
}

function dosTime(date: Date) {
  const year = Math.max(1980, date.getFullYear());
  return {
    time: (date.getHours() << 11) | (date.getMinutes() << 5) | Math.floor(date.getSeconds() / 2),
    date: ((year - 1980) << 9) | ((date.getMonth() + 1) << 5) | date.getDate(),
  };
}

/** A plain zip (deflate, UTF-8 names) that Windows Explorer, 7-Zip and Python open. */
export function zipEntries(entries: Entry[]) {
  const parts: Buffer[] = [];
  const central: Buffer[] = [];
  let offset = 0;
  for (const entry of entries) {
    const name = Buffer.from(entry.name.replace(/\\/g, "/"), "utf8");
    const packed = deflateRawSync(entry.data);
    const crc = crc32(entry.data);
    const { time, date } = dosTime(entry.mtime);
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0x0800, 6);
    local.writeUInt16LE(8, 8);
    local.writeUInt16LE(time, 10);
    local.writeUInt16LE(date, 12);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(packed.length, 18);
    local.writeUInt32LE(entry.data.length, 22);
    local.writeUInt16LE(name.length, 26);
    local.writeUInt16LE(0, 28);
    const header = Buffer.alloc(46);
    header.writeUInt32LE(0x02014b50, 0);
    header.writeUInt16LE(20, 4);
    header.writeUInt16LE(20, 6);
    header.writeUInt16LE(0x0800, 8);
    header.writeUInt16LE(8, 10);
    header.writeUInt16LE(time, 12);
    header.writeUInt16LE(date, 14);
    header.writeUInt32LE(crc, 16);
    header.writeUInt32LE(packed.length, 20);
    header.writeUInt32LE(entry.data.length, 24);
    header.writeUInt16LE(name.length, 28);
    header.writeUInt32LE(offset, 42);
    central.push(header, name);
    parts.push(local, name, packed);
    offset += local.length + name.length + packed.length;
  }
  const directory = Buffer.concat(central);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(entries.length, 8);
  end.writeUInt16LE(entries.length, 10);
  end.writeUInt32LE(directory.length, 12);
  end.writeUInt32LE(offset, 16);
  return Buffer.concat([...parts, directory, end]);
}

async function list(folder: string) {
  try { return await readdir(folder, { withFileTypes: true }); } catch { return []; }
}

async function filesIn(folder: string, pattern: RegExp, prefix: string, out: Source[]) {
  for (const item of await list(folder)) {
    if (item.isFile() && pattern.test(item.name)) out.push({ name: `${prefix}/${item.name}`, path: join(folder, item.name) });
  }
}

/** The newest subfolders whose name matches, newest first. */
async function newestFolders(folder: string, pattern: RegExp, count: number) {
  const found: { path: string; name: string; time: number }[] = [];
  for (const item of await list(folder)) {
    if (!item.isDirectory() || !pattern.test(item.name)) continue;
    const path = join(folder, item.name);
    const info = await stat(path).catch(() => undefined);
    if (info) found.push({ path, name: item.name, time: info.mtimeMs });
  }
  return found.sort((a, b) => b.time - a.time).slice(0, count);
}

async function saveListing(folder: string) {
  const lines: string[] = [];
  for (const item of await list(folder)) {
    if (!item.isFile()) continue;
    const info = await stat(join(folder, item.name)).catch(() => undefined);
    if (info) lines.push(`${item.name}\t${info.size} bytes\t${info.mtime.toISOString()}`);
  }
  return lines.sort();
}

/** One game profile (Saved\ of the game): its logs, the newest crash reports, a list of the saves. */
async function profile(saved: string, prefix: string, out: Source[], listings: string[]) {
  await filesIn(join(saved, "Logs"), /\.(log|txt)$/i, `${prefix}/Logs`, out);
  for (const crash of await newestFolders(join(saved, "Crashes"), /.*/, 3)) {
    await filesIn(crash.path, /\.(log|txt|xml|runtime-xml|json)$/i, `${prefix}/Crashes/${crash.name}`, out);
  }
  const saves = await saveListing(join(saved, "SaveGames"));
  if (saves.length) listings.push(`${prefix}/SaveGames:`, ...saves.map(line => "  " + line), "");
}

/** Mailbox folders of the Steam bridge (Controls-*): bridge logs and the last world lines both ways. */
async function mailboxes(root: string, prefix: string, out: Source[]) {
  for (const box of await newestFolders(root, /^Controls-/i, 3)) {
    await filesIn(box.path, /\.(log|txt)$/i, `${prefix}/${box.name}`, out);
  }
}

export async function findSources(plan: LogPlan) {
  const sources: Source[] = [];
  const listings: string[] = [];
  for (const file of plan.launcherLogs) sources.push({ name: `launcher/${basename(file)}`, path: file });
  const data = join(plan.appDir, "Coop", "LauncherData");
  await filesIn(data, /\.(log|txt|json)$/i, "LauncherData", sources);
  await mailboxes(data, "LauncherData", sources);
  for (const item of await list(data)) {
    if (item.isDirectory() && !/^Controls-/i.test(item.name)) await profile(join(data, item.name, "Saved"), `LauncherData/${item.name}`, sources, listings);
  }
  if (plan.gameDir) {
    const ue4ss = join(plan.gameDir, "Partisans", "Binaries", "Win64", "ue4ss");
    await filesIn(ue4ss, /^(UE4SS.*\.log|UE4SS-settings\.ini)$/i, "game/ue4ss", sources);
    await filesIn(join(ue4ss, "Mods"), /^(mods|enabled)\.txt$/i, "game/ue4ss/Mods", sources);
    await mailboxes(join(ue4ss, "PartisansCoopMailbox"), "game/ue4ss/PartisansCoopMailbox", sources);
  }
  for (const root of plan.extraMailboxRoots ?? []) await mailboxes(root, `mailbox-${basename(root)}`, sources);
  if (plan.localAppData) await profile(join(plan.localAppData, "Partisans", "Saved"), "game-profile", sources, listings);
  return { sources, listings };
}

const stamp = (date: Date) => {
  const two = (value: number) => String(value).padStart(2, "0");
  return `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())}_${two(date.getHours())}-${two(date.getMinutes())}-${two(date.getSeconds())}`;
};

/** Collects the logs into outDir: a new zip, and the same files unpacked in outDir\latest. */
export async function collectLogs(plan: LogPlan, outDir: string, now = new Date()) {
  const { sources, listings } = await findSources(plan);
  const entries: Entry[] = [];
  const report: string[] = [];
  let total = 0;
  for (const source of sources) {
    const info = await stat(source.path).catch(() => undefined);
    if (!info?.isFile()) continue;
    if (info.size > fileLimit || total + info.size > totalLimit) { report.push(`skipped (too big)\t${source.name}\t${info.size} bytes`); continue; }
    const data = await readFile(source.path).catch(() => undefined);
    if (!data) { report.push(`skipped (cannot read)\t${source.name}`); continue; }
    total += data.length;
    entries.push({ name: source.name, data, mtime: info.mtime });
    report.push(`${source.name}\t${data.length} bytes\t${info.mtime.toISOString()}\t${source.path}`);
  }
  const infoText = [
    `Partisans 1941 co-op logs, collected ${now.toISOString()}`,
    ...plan.info.map(([key, value]) => `${key}: ${value}`),
    "",
    "Files:",
    ...report,
    "",
    ...(listings.length ? ["Save games (names only, not copied):", ...listings] : ["Save games: none found"]),
  ].join("\r\n");
  entries.unshift({ name: "info.txt", data: Buffer.from("\ufeff" + infoText, "utf8"), mtime: now });

  await mkdir(outDir, { recursive: true });
  const zip = join(outDir, `Partisans-Coop-logs-${stamp(now)}.zip`);
  await writeFile(zip, zipEntries(entries));
  const latest = join(outDir, "latest");
  await rm(latest, { recursive: true, force: true });
  for (const entry of entries) {
    const target = join(latest, ...entry.name.split("/"));
    await mkdir(dirname(target), { recursive: true });
    await writeFile(target, entry.data);
  }
  const zips = (await list(outDir)).filter(item => item.isFile() && /^Partisans-Coop-logs-.*\.zip$/.test(item.name)).map(item => item.name).sort();
  for (const old of zips.slice(0, Math.max(0, zips.length - keepZips))) await rm(join(outDir, old), { force: true });
  return { zip, files: entries.length, bytes: total };
}

/** The newest change among the files a collection would take: to collect again only after a new session. */
export async function newestLogTime(plan: LogPlan) {
  const { sources } = await findSources(plan);
  let newest = 0;
  for (const source of sources) {
    if (source.name.startsWith("launcher/")) continue;
    const info = await stat(source.path).catch(() => undefined);
    if (info && info.mtimeMs > newest) newest = info.mtimeMs;
  }
  return newest;
}

/** The game folder from Steam's library list, for when Steam itself cannot be asked. */
export async function findGameInLibraries(steamDirs: string[]) {
  const libraries = new Set<string>();
  for (const steam of steamDirs) {
    libraries.add(steam);
    const vdf = await readFile(join(steam, "steamapps", "libraryfolders.vdf"), "utf8").catch(() => "");
    for (const match of vdf.matchAll(/"path"\s+"([^"]+)"/g)) libraries.add(match[1].replace(/\\\\/g, "\\"));
  }
  for (const library of libraries) {
    const game = join(library, "steamapps", "common", "Partisans 1941");
    const exe = await stat(join(game, "Partisans", "Binaries", "Win64", "Partisans-Win64-Shipping.exe")).catch(() => undefined);
    if (exe?.isFile()) return game;
  }
  return undefined;
}
