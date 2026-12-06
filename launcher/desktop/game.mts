import { execFile, spawn } from "node:child_process";
import { once } from "node:events";
import { stat } from "node:fs/promises";
import { isAbsolute, join } from "node:path";
import { setTimeout } from "node:timers/promises";
import { promisify } from "node:util";

const run = promisify(execFile);
const tasklist = join(process.env.SystemRoot ?? "C:\\Windows", "System32", "tasklist.exe");
const gameProcess = "Partisans-Win64-Shipping.exe";
export const gameId = 1227530;

export async function validateInstalledGame(installDir: string) {
  const file = isAbsolute(installDir) && await stat(join(installDir, "Partisans.exe")).catch(() => undefined);
  if (!file || !file.isFile()) throw new Error("В папке игры Steam не найден Partisans.exe. Проверь файлы игры в Steam.");
}

export async function isGameRunning() {
  const { stdout } = await run(tasklist, ["/FI", `IMAGENAME eq ${gameProcess}`, "/FO", "CSV", "/NH"], {
    windowsHide: true,
    timeout: 5000,
  });
  return stdout.split(/\r?\n/).some(line => line.toLowerCase().startsWith(`"${gameProcess.toLowerCase()}",`));
}

export async function launchSteamGame(
  installDir: string, steamDir: string, language: "ru" | "en", log: (message: string) => void,
): Promise<"running" | "started"> {
  await validateInstalledGame(installDir);
  if (await isGameRunning()) return "running";

  const steam = join(steamDir, "steam.exe");
  const client = isAbsolute(steamDir) && await stat(steam).catch(() => undefined);
  if (!client || !client.isFile()) throw new Error("Не найден steam.exe. Открой клиент Steam и перезапусти лаунчер.");
  const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/^steam(app|game)id$/i.test(key)));
  const args = ["-applaunch", String(gameId), `-culture=${language}`, `-language=${language}`];
  const child = spawn(steam, args, { cwd: steamDir, env, detached: true, stdio: "ignore", windowsHide: true });
  await once(child, "spawn");
  child.unref();
  log(`Steam launch requested for ${gameId} (PID ${child.pid})`);

  const deadline = Date.now() + 20000;
  do {
    if (await isGameRunning()) {
      log("Partisans-Win64-Shipping.exe detected");
      return "started";
    }
    await setTimeout(750);
  } while (Date.now() < deadline);
  throw new Error("Игра пока не открылась. Переключись в Steam и проверь, ждёт ли он выбора варианта запуска. Если там зависла предыдущая попытка, отмени её и запусти игру из библиотеки Steam.");
}
