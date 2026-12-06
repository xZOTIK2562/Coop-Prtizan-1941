// Checks "Собрать логи" on a made-up launcher and game folder. Run after `npm run build`: node scripts/test-logs.mjs
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { collectLogs, crc32, newestLogTime } from "../dist-desktop/logs.mjs";

const root = mkdtempSync(join(tmpdir(), "logs-test-"));
const put = (path, text = "x") => { mkdirSync(dirname(path), { recursive: true }); writeFileSync(path, text); return path; };
try {
  assert.equal(crc32(Buffer.from("123456789")), 0xcbf43926, "crc32");
  const app = join(root, "Партизаны 1941");
  const data = join(app, "Coop", "LauncherData");
  const game = join(root, "steamapps", "common", "Partisans 1941");
  const launcherLog = put(join(root, "state", "launcher.log"), "launcher started\n");
  put(join(data, "Launch-user.log"), "launch\n");
  put(join(data, "Scan-Host.txt"), "scan\n");
  put(join(data, "Controls-old", "Steam-bridge.log"), "old bridge\n");
  put(join(data, "Controls-new", "Steam-bridge.log"), "new bridge\n");
  put(join(data, "Controls-new", "peer-world.txt"), "M /Game/GameMap/1_Main/M1.M1\n");
  put(join(data, "Host", "Saved", "Logs", "Partisans.log"), "game log\n");
  put(join(data, "Host", "Saved", "Crashes", "crash1", "CrashContext.runtime-xml"), "<xml/>");
  put(join(data, "Host", "Saved", "Crashes", "crash1", "UE4Minidump.dmp"), "dump");
  put(join(data, "Host", "Saved", "SaveGames", "AutoSave_M1.sav"), "secret save data");
  const ue4ssLog = put(join(game, "Partisans", "Binaries", "Win64", "ue4ss", "UE4SS.log"), "[Lua] Loaded 1.7.2 (mirror)\n");
  put(join(game, "Partisans", "Binaries", "Win64", "ue4ss", "Mods", "mods.txt"), "PartisansSecondFighter : 1\n");
  put(join(game, "Partisans", "Binaries", "Win64", "ue4ss", "PartisansCoopMailbox", "Controls-x", "world.txt"), "S 1 2\n");
  const plan = { launcherLogs: [launcherLog], appDir: app, gameDir: game, info: [["Launcher", "1.7.2"]] };

  const out = join(app, "Logs");
  const result = await collectLogs(plan, out, new Date(2026, 11, 6, 19, 30, 5));
  assert.ok(result.zip.endsWith("Partisans-Coop-logs-2026-12-06_19-30-05.zip"), result.zip);
  const names = JSON.parse(execFileSync("python3", ["-I", "-c",
    "import json,sys,zipfile\nz=zipfile.ZipFile(sys.argv[1])\nassert z.testzip() is None\nprint(json.dumps(z.namelist()))", result.zip]).toString());
  for (const name of ["info.txt", "launcher/launcher.log", "LauncherData/Launch-user.log", "LauncherData/Scan-Host.txt",
    "LauncherData/Controls-new/Steam-bridge.log", "LauncherData/Controls-new/peer-world.txt", "LauncherData/Host/Logs/Partisans.log",
    "LauncherData/Host/Crashes/crash1/CrashContext.runtime-xml", "game/ue4ss/UE4SS.log", "game/ue4ss/Mods/mods.txt",
    "game/ue4ss/PartisansCoopMailbox/Controls-x/world.txt"]) assert.ok(names.includes(name), `missing ${name}: ${names}`);
  assert.ok(!names.some(name => name.endsWith(".dmp") || name.endsWith(".sav")), "dumps or saves were copied");
  const info = readFileSync(join(out, "latest", "info.txt"), "utf8");
  assert.ok(info.includes("AutoSave_M1.sav") && info.includes("Launcher: 1.7.2") && info.includes("game/ue4ss/UE4SS.log"), info);
  assert.equal(readFileSync(join(out, "latest", "game", "ue4ss", "UE4SS.log"), "utf8"), "[Lua] Loaded 1.7.2 (mirror)\n");

  // Only the 10 newest archives are kept; latest\ always holds the newest collection.
  for (let i = 0; i < 12; i++) await collectLogs(plan, out, new Date(2026, 11, 7, 10, i, 0));
  const zips = readdirSync(out).filter(name => name.endsWith(".zip"));
  assert.equal(zips.length, 10, zips.join(", "));
  assert.ok(!zips.includes("Partisans-Coop-logs-2026-12-06_19-30-05.zip"), "the oldest archive was kept");

  // A new game session makes the logs newer than the last collection.
  const before = await newestLogTime(plan);
  const later = new Date(Date.now() + 60_000);
  utimesSync(ue4ssLog, later, later);
  assert.ok(await newestLogTime(plan) > before, "a newer UE4SS.log was not noticed");
  // Nothing there at all: still an archive with info.txt.
  const empty = await collectLogs({ launcherLogs: [], appDir: join(root, "nothing"), info: [] }, join(root, "empty-out"));
  assert.ok(existsSync(empty.zip) && empty.files === 1);
  console.log("logs tests passed");
} finally {
  rmSync(root, { recursive: true, force: true });
}
