import { app, BrowserWindow, dialog, ipcMain, net, shell } from "electron";
import Store from "electron-store";
import steamworks from "steamworks.js";
import { mkdirSync, mkdtempSync, existsSync, appendFileSync, statSync, renameSync, copyFileSync, writeFileSync, readFileSync, readdirSync, rmSync } from "node:fs";
import { basename, join, dirname } from "node:path";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";
import { gameId, isGameRunning, launchSteamGame, validateInstalledGame } from "./game.mjs";
import { checkLocalUpdates, localVersion, updateCatalog } from "./updates.mjs";
import semver from "semver";
import { downloadUpdate, fetchManifest, installScript, isNewer, manifestUrl, pickDownload, type UpdateManifest } from "./selfupdate.mjs";
import { coopPeer, launchBlocker, missions, MockLobbyService, type LobbyService, type LobbyType, type Room } from "./lobbies.mjs";
import { SteamLobbyService } from "./steam.mjs";
import { collectLogs, findGameInLibraries, newestLogTime, type LogPlan } from "./logs.mjs";
import { release as osRelease } from "node:os";

let mock = process.argv.includes("--mock");
const smoke = mock && process.argv.includes("--smoke");
// Opened directly (desktop shortcut) instead of through Start-Steam-Test.cmd: still use the game's App ID,
// otherwise Steamworks fails with "No appID found" and the launcher falls back to the demo.
const appIdDefaulted = !process.argv.includes("--mock") && !process.env.PARTISANS_TEST_APP_ID && !process.env.SteamAppId;
if (appIdDefaulted) process.env.PARTISANS_TEST_APP_ID = String(gameId);
const usesGameAppId = Number(process.env.PARTISANS_TEST_APP_ID || process.env.SteamAppId) === gameId;
if (smoke) app.setPath("userData", mkdtempSync(join(app.getPath("temp"), "partisans-smoke-")));
const settings = new Store({ defaults: { volume: 70, language: "ru", region: "Любой", zoom: 1, updateUrl: "",
  theme: "brass", background: "camp", backgroundType: "image/png", dim: 30, motion: true, maximized: false,
  coopMode: "mirror", discord: "", logsCollectedAt: 0 } });
/** The project's Discord server; a different one can be set in the settings. */
const defaultDiscord = "https://discord.gg/hzkW9RQ6C2";
function cleanDiscord(value: unknown): string | undefined {
  if (typeof value !== "string" || !value.trim()) return undefined;
  try {
    const url = new URL(value.trim());
    const host = url.hostname.replace(/^www\./, "");
    if (url.protocol === "https:" && (host === "discord.gg" || (host === "discord.com" && url.pathname.startsWith("/invite/")))) return url.toString();
  } catch { /* not a URL */ }
  return undefined;
}
const discordUrl = () => cleanDiscord(settings.get("discord")) ?? defaultDiscord;
const themes = ["brass", "red", "forest", "steel", "winter"];
const backgrounds = ["camp", "dark", "custom"];
const zooms = [0.8, 0.9, 1, 1.1, 1.2, 1.35, 1.5];
const imageTypes: Record<string, string> = { png: "image/png", jpg: "image/jpeg", jpeg: "image/jpeg", webp: "image/webp", gif: "image/gif" };
const backgroundFile = () => join(app.getPath("userData"), "background.img");
function currentSettings() {
  return { volume: settings.get("volume"), language: settings.get("language"), region: settings.get("region"), zoom: settings.get("zoom"),
    updateUrl: settings.get("updateUrl"), theme: settings.get("theme"), background: settings.get("background"), dim: settings.get("dim"),
    motion: settings.get("motion"), maximized: Boolean(window?.isMaximized()), fullscreen: Boolean(window?.isFullScreen()),
    coopMode: settings.get("coopMode"), discord: cleanDiscord(settings.get("discord")) ?? "", discordDefault: defaultDiscord,
    updateDefault: defaultUpdateChannel };
}
let window: BrowserWindow | null = null;
let service: LobbyService | undefined;
let joining: string | null = null;
let gameLaunch: Promise<"running" | "started"> | undefined;
let handingOffGame = false;
let updateCheck: Promise<string> | undefined;
let error = "";
let stateDir: string;
let logPath: string;
const directory = dirname(fileURLToPath(import.meta.url));

function log(message: string) {
  if (!logPath) return;
  try {
    if (existsSync(logPath) && statSync(logPath).size > 524288) renameSync(logPath, logPath + ".1");
    appendFileSync(logPath, new Date().toISOString() + " " + message.replace(/[\r\n]/g, " ") + "\n");
  } catch { /* Logging must not crash the launcher. */ }
}

function initialize() {
  if (service) return;
  try {
    service = mock ? new MockLobbyService() : new SteamLobbyService(id => {
      joining = id;
      window?.webContents.send("launcher:invite-received", id);
    }, log, () => {
      window?.webContents.send("launcher:lobby-changed");
      followHostLaunch();
    });
    error = "";
    log("Backend initialized: " + (mock ? "mock" : "Steam"));
  } catch (failure) {
    error = "Не удалось подключиться к Steam. Открой Steam и нажми «Повторить».";
    log(String(failure));
  }
}

/**
 * Where the launcher looks for updates: latest.json of the project's newest GitHub release. Another channel can be
 * set in the settings window or with PARTISANS_UPDATE_URL. See desktop/selfupdate.mts for the manifest format.
 */
const defaultUpdateChannel = "https://github.com/xZOTIK2562/Coop-Prtizan-1941/releases/latest/download/latest.json";
// The smoke test checks the bundled catalog instead of going online.
const updateChannelUrl = () => smoke ? "" : (settings.get("updateUrl") as string) || process.env.PARTISANS_UPDATE_URL || defaultUpdateChannel;
const stableExeName = "Партизаны 1941.exe";
let availableUpdate: UpdateManifest | undefined;
let installing = false;

/**
 * The installed bundle's version: the launcher's own, or the newer one in latest.yml next to it, which a release
 * that changed only the Coop folder brings along. Otherwise such a release would be offered again and again.
 */
async function installedVersion() {
  const adjacent = join(process.env.PORTABLE_EXECUTABLE_DIR || dirname(app.getPath("exe")), updateCatalog);
  const bundle = await localVersion(adjacent).catch(failure => { log("latest.yml next to the launcher: " + String(failure)); return undefined; });
  return bundle && semver.gt(bundle, app.getVersion()) ? bundle : app.getVersion();
}
let installed = "";

/** What the renderer shows on the update button: the version and how much will be downloaded. */
function updateInfo(update: UpdateManifest) {
  const { part, kind } = pickDownload(update, app.getVersion());
  return { version: update.version, notes: update.notes, size: part.size, kind };
}

async function lookForUpdate() {
  const channel = updateChannelUrl();
  if (!channel) return undefined;
  const manifest = await fetchManifest(net.fetch as typeof fetch, channel);
  installed = await installedVersion();
  availableUpdate = isNewer(manifest, installed) ? manifest : undefined;
  log(`Update check: channel ${manifestUrl(channel)}, latest ${manifest.version}, current ${installed}`);
  if (availableUpdate) window?.webContents.send("launcher:update-available", updateInfo(availableUpdate));
  return manifest;
}

function state() {
  const launchClosesLobby = !mock && usesGameAppId;
  return { mock, error, launchClosesLobby, update: availableUpdate && updateInfo(availableUpdate), profile: service?.profile() ?? null, missions, invite: joining, friends: service?.friends() ?? [] };
}
function lobbyService() {
  if (!service) throw new Error("Steam пока недоступен.");
  return service;
}
function readCode(value: unknown) {
  if (typeof value !== "string" || !/^\d{1,20}$/.test(value) || BigInt(value) > 18446744073709551615n)
    throw new Error("Введи числовой код Steam-лобби.");
  return value;
}
function timeout<T>(promise: Promise<T>, message = "Steam не ответил за 15 секунд.") {
  let timer: ReturnType<typeof setTimeout>;
  return Promise.race([promise, new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error(message)), 15000);
  })]).finally(() => clearTimeout(timer));
}

const appFolder = () => process.env.PORTABLE_EXECUTABLE_DIR || dirname(app.getPath("exe"));
const coopScript = () => join(appFolder(), "Coop", "Launch.ps1");
/** Collected logs: next to the launcher, so they can be sent as one zip or read from Logs\latest. */
const logsFolder = () => join(appFolder(), "Logs");

async function logPlan(): Promise<LogPlan> {
  let gameDir: string | undefined;
  try { if (service instanceof SteamLobbyService) gameDir = service.gameLaunchPaths().installDir; } catch { /* Steam is not running */ }
  gameDir ??= await findGameInLibraries(["C:\\Program Files (x86)\\Steam", "C:\\Program Files\\Steam"]);
  const launcherLogs = stateDir && existsSync(stateDir)
    ? readdirSync(stateDir).filter(name => /\.log(\.\d+)?$/i.test(name)).map(name => join(stateDir, name)) : [];
  return {
    launcherLogs, appDir: appFolder(), gameDir, localAppData: process.env.LOCALAPPDATA,
    extraMailboxRoots: [process.env.PUBLIC ? join(process.env.PUBLIC, "Partisans1941Coop") : "", "C:\\Partisans1941Coop"].filter(Boolean),
    info: [["Launcher", app.getVersion()], ["Installed version", installed || app.getVersion()], ["Launcher folder", appFolder()],
      ["Game folder", gameDir ?? "not found"], ["Windows", osRelease()], ["Mode", mock ? "demo" : "steam"]],
  };
}

/** After a game session, the launcher collects the logs by itself the next time it starts. */
async function collectNewLogs() {
  const plan = await logPlan();
  const newest = await newestLogTime(plan);
  if (!newest || newest <= (settings.get("logsCollectedAt") as number ?? 0)) return;
  const result = await collectLogs(plan, logsFolder());
  settings.set("logsCollectedAt", Date.now());
  log(`Logs collected automatically: ${result.files} files in ${result.zip}`);
}
const coopAvailable = () => existsSync(coopScript());
const viaStartupScript = () => process.env.PARTISANS_STEAM_HANDOFF === "1" && Boolean(process.env.PARTISANS_HANDOFF_FILE);
const powershellPath = () => join(process.env.SystemRoot ?? "C:\\Windows", "System32", "WindowsPowerShell", "v1.0", "powershell.exe");
const psQuote = (value: string) => "'" + value.replace(/'/g, "''") + "'";

/**
 * Runs PowerShell once this launcher has exited (Steam must no longer see the launcher as the running game), with no
 * window at all. A first PowerShell gets a console without a window (windowsHide) and only starts the real script
 * hidden with Start-Process: that one is not part of the launcher's job, so it outlives the launcher. The script sits
 * in a temporary .ps1 file to avoid quoting trouble; its output goes to after-exit.log, and an error is shown in a
 * message box, the only window it may open.
 */
let afterExitStarted: Promise<void> = Promise.resolve();
function runAfterExit(title: string, body: string) {
  const script = join(app.getPath("temp"), `partisans-after-exit-${process.pid}-${Date.now()}.ps1`);
  const transcript = join(stateDir, "after-exit.log");
  const text = [
    `$ErrorActionPreference = 'Continue'`,
    `try { Start-Transcript -LiteralPath ${psQuote(transcript)} -Append | Out-Null } catch { }`,
    `Write-Host 'Партизаны 1941: ждём закрытия лаунчера...'`,
    `Wait-Process -Id ${process.pid} -ErrorAction SilentlyContinue`,
    `Start-Sleep -Seconds 3`,
    `$failed = $null`,
    `try {`,
    body,
    `} catch { Write-Host $_.Exception.Message; $failed = $_.Exception.Message }`,
    `try { Stop-Transcript | Out-Null } catch { }`,
    `Remove-Item -LiteralPath ${psQuote(script)} -ErrorAction SilentlyContinue`,
    `if ($failed) {`,
    `  Add-Type -AssemblyName System.Windows.Forms`,
    `  [void][System.Windows.Forms.MessageBox]::Show($failed + "\`r\`n\`r\`nЖурнал: " + ${psQuote(transcript)}, ${psQuote(title)}, 'OK', 'Error')`,
    `}`,
  ].join("\r\n");
  writeFileSync(script, "\uFEFF" + text, "utf8");
  const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/^(steam(app|game)id|partisans_test_app_id)$/i.test(key)));
  const inner = ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-File", `"${script}"`]
    .map(psQuote).join(",");
  const outer = `Start-Process -FilePath ${psQuote(powershellPath())} -WindowStyle Hidden -ArgumentList ${inner}`;
  const child = spawn(powershellPath(), ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-Command", outer],
    { stdio: "ignore", env, windowsHide: true });
  // The first PowerShell belongs to this process's job and dies with it: exit only once it has started the script.
  afterExitStarted = new Promise(resolve => {
    const timer = setTimeout(resolve, 8000);
    child.once("exit", code => { clearTimeout(timer); log(`After-exit starter exited with ${code}`); resolve(); });
    child.once("error", failure => { clearTimeout(timer); log("After-exit starter failed: " + String(failure)); resolve(); });
  });
  log(`After-exit script ${script} started hidden (PID ${child.pid}); output: ${transcript}`);
}

/**
 * Leaves the Steam lobby and exits so the game can start.
 * Started by Start-Steam-Test.cmd: exit 70 = plain launch in Russian, 71 = in English, 72 = co-op mod (see handoff file).
 * Opened directly: for co-op, a detached PowerShell waits for this launcher to exit and then runs Coop\Launch.ps1 itself.
 */
function handOffGame(lobby: SteamLobbyService, room: Room, language: "ru" | "en", delay: number) {
  if (handingOffGame) return;
  const self = lobby.profile().id;
  const peer = coopAvailable() ? coopPeer(room, self) : undefined;
  let code = language === "ru" ? 70 : 71;
  if (peer) {
    const handoff = JSON.stringify({ role: room.owner ? "host" : "client", peerSteamId: peer, selfSteamId: self, language, lobbyId: room.id,
      coopMode: room.coopMode === "join" ? "join" : "mirror" });
    if (viaStartupScript()) {
      writeFileSync(process.env.PARTISANS_HANDOFF_FILE!, handoff);
      code = 72;
    } else {
      const file = join(app.getPath("temp"), `partisans-handoff-${process.pid}-${Date.now()}.json`);
      writeFileSync(file, handoff);
      runAfterExit("Partisans 1941 co-op", [
        `Write-Host 'Запускаем кооп-мод: ${room.owner ? "хост" : "клиент"}'`,
        `$global:LASTEXITCODE = 0`,
        `& ${psQuote(coopScript())} -SteamP2P -SecondFighter -HandoffFile ${psQuote(file)}`,
        `$code = $LASTEXITCODE`,
        `Remove-Item -LiteralPath ${psQuote(file)} -ErrorAction SilentlyContinue`,
        `if ($code) { throw "Кооп-мод завершился с ошибкой (код $code). Подробности выше и в Coop\\LauncherData\\Launch-*.log" }`,
      ].join("\r\n"));
      code = 0;
    }
  } else if (!viaStartupScript()) {
    // Plain launch without the startup script: start the game through Steam once this launcher has exited.
    runAfterExit("Partisans 1941", [
      `Write-Host 'Открываем Partisans 1941 через Steam...'`,
      `$steam = (Get-ItemProperty 'HKCU:\\Software\\Valve\\Steam' -ErrorAction SilentlyContinue).SteamExe`,
      `if ($steam -and (Test-Path -LiteralPath $steam)) { Start-Process -FilePath $steam -ArgumentList '-applaunch ${gameId} -culture=${language} -language=${language}' }`,
      `else { Start-Process 'steam://run/${gameId}' }`,
    ].join("\r\n"));
    code = 0;
  }
  handingOffGame = true;
  log(`Leaving Steam lobby and handing launch of ${gameId} over (code ${code}${peer ? `, ${room.owner ? "host" : "client"}, peer ${peer}` : ""}, script=${viaStartupScript()})`);
  setTimeout(() => {
    void afterExitStarted.then(() => {
      try { lobby.close(); }
      catch (failure) { log(String(failure)); }
      finally { service = undefined; app.exit(code); }
    });
  }, delay);
}

/**
 * Lobby member: follows the host's campaign launch with the co-op mod in client mode.
 * Runs automatically when the signal arrives (only if we pressed «Готов»), or from the «Войти в игру хоста» button.
 */
let ignoredLaunchSignal = "";
function followHostLaunch(manual = false): string | undefined {
  const lobby = service;
  if (!(lobby instanceof SteamLobbyService) || handingOffGame) return;
  const host = lobby.launchAnnouncedBy();
  if (!host) { if (manual) throw new Error("Хост ещё не запустил кампанию."); return; }
  if (!manual && host === ignoredLaunchSignal) return;
  const room = lobby.current();
  const self = lobby.profile().id;
  const campaign = missions.find(mission => mission.id === "campaign")!;
  // The host only sends the signal for a two-player campaign, so trust it rather than our copy of the lobby data.
  // Once the host has left, the lobby only lists us: the announcer from the signal is the co-op peer.
  // We follow the host, so we are always the client, even if Steam already passed lobby ownership to us.
  const others = room?.members?.filter(member => member.id !== self) ?? [];
  const members = [{ id: self, name: "", ready: true }, others.find(member => member.id === host) ?? { id: host, name: "", ready: true }];
  const coopRoom: Room | undefined = room ? { ...room, mission: campaign, owner: false, members } : undefined;
  const ready = room?.members?.find(member => member.id === self)?.ready ?? false;
  const problem = !coopRoom ? "Лобби уже закрыто."
    : !coopAvailable() ? "Рядом с лаунчером нет папки Coop с кооп-модом."
    : !usesGameAppId ? "Лаунчер открыт с чужим App ID. Закрой его и открой exe заново, без своих переменных PARTISANS_TEST_APP_ID или SteamAppId."
    : !manual && !ready ? "Ты не нажал «Готов»."
    : undefined;
  log(`Launch signal from ${host} (${manual ? "button" : "auto"}): members=${room?.members?.length ?? 0}, ready=${ready}, script=${viaStartupScript()}, coop=${coopAvailable()}, problem=${problem ?? "none"}`);
  if (problem) {
    ignoredLaunchSignal = host;
    if (manual) throw new Error(problem);
    window?.webContents.send("launcher:notice", `Хост запустил кампанию. ${problem} Можно нажать «Войти в игру хоста».`);
    return;
  }
  window?.webContents.send("launcher:notice", "Хост запустил кампанию. Лаунчер закрывается, игра подключится к хосту.");
  handOffGame(lobby, coopRoom!, settings.get("language") === "en" ? "en" : "ru", 1500);
  return "Лаунчер закрывается, игра подключится к хосту.";
}

const commands: Record<string, (value: any) => unknown> = {
  state, retry: () => { initialize(); return state(); },
  demo: () => { if (!service) { mock = true; initialize(); } return state(); },
  list: () => timeout(lobbyService().list()),
  lobby: () => lobbyService().current(), ready: () => lobbyService().ready(), leave: () => lobbyService().leave(),
  create: value => {
    const mission = missions.find(m => m.id === value?.mission);
    const modes = new Set<LobbyType>(["friends", "public", "invite"]);
    if (!mission || !modes.has(value?.type) || !["Любой", "Европа", "Азия"].includes(value?.region)) throw new Error("Неверные параметры лобби.");
    const coopMode = value?.coopMode === "join" ? "join" : "mirror";
    settings.set("coopMode", coopMode);
    return timeout(lobbyService().create({ mission, type: value.type, region: value.region, coopMode }));
  },
  "coop-mode": value => {
    const mode = value === "join" ? "join" : "mirror";
    settings.set("coopMode", mode);
    return lobbyService().current() ? lobbyService().setCoopMode(mode) : null;
  },
  profile: () => service?.profile() ?? null,
  discord: () => {
    const url = discordUrl();
    if (!url) throw new Error("Ссылка на Discord-сервер не задана. Укажи её в настройках.");
    return shell.openExternal(url);
  },
  join: value => { joining = null; return timeout(lobbyService().join(readCode(value))); },
  invite: value => {
    if (mock && !["f1", "f2"].includes(value)) throw new Error("Выбери друга.");
    if (value !== undefined && value !== null && !/^(f\d|\d{17})$/.test(String(value))) throw new Error("Неверный друг.");
    lobbyService().invite(value ? String(value) : "");
  },
  friends: () => service?.friends() ?? [],
  overlay: () => lobbyService().overlay(),
  play: async () => {
    const activeLobbyService = lobbyService();
    const room = activeLobbyService.current();
    if (room?.launchedBy) return followHostLaunch(true);
    const blocked = launchBlocker(room);
    if (blocked) throw new Error(blocked);
    if (!(activeLobbyService instanceof SteamLobbyService)) return "Демо: отряд готов к запуску.";
    const { installDir, steamDir } = activeLobbyService.gameLaunchPaths();
    const language = settings.get("language") === "en" ? "en" : "ru";
    if (usesGameAppId) {
      if (await isGameRunning()) return "Игра уже запущена.";
      await validateInstalledGame(installDir);
      const coop = coopAvailable() && coopPeer(room, activeLobbyService.profile().id);
      if (coop) activeLobbyService.announceLaunch();
      // The lobby members need a moment to receive the launch signal before the host leaves the lobby.
      handOffGame(activeLobbyService, room!, language, coop ? 2500 : 300);
      return coop ? "Лаунчер закрывается. Кооп-мод запустит кампанию для обоих игроков."
        : "Лаунчер закрывается. Игру запустит Steam.";
    }
    gameLaunch ??= launchSteamGame(installDir, steamDir, language, log).finally(() => { gameLaunch = undefined; });
    const result = await gameLaunch;
    const status = result === "running" ? "Игра уже запущена." : "Игра запущена.";
    return room?.mission.id === "campaign" ? `${status} Выбери «Новая игра» или загрузку сохранения в меню игры.` : status;
  },
  logs: async () => { const result = await shell.openPath(stateDir); if (result) throw new Error(result); },
  "collect-logs": async () => {
    const result = await collectLogs(await logPlan(), logsFolder());
    settings.set("logsCollectedAt", Date.now());
    log(`Logs collected: ${result.files} files in ${result.zip}`);
    shell.showItemInFolder(result.zip);
    return `Логи собраны: ${result.files} файлов в архиве Logs\\${basename(result.zip)}. Папка открыта, перетащите архив в чат.`;
  },
  "save-log": async () => {
    if (!existsSync(logPath)) throw new Error("Журнал пока пуст.");
    const target = await dialog.showSaveDialog(window!, { defaultPath: "Partisans-Launcher.log" });
    if (!target.canceled && target.filePath) copyFileSync(logPath, target.filePath);
  },
  updates: async () => {
    if (process.argv.includes("--no-update")) return "Проверка обновлений отключена параметром запуска.";
    if (updateChannelUrl()) {
      if (!updateCheck) updateCheck = lookForUpdate().then(manifest => availableUpdate
        ? `Доступна версия ${availableUpdate.version}. Нажми «Обновить».`
        : `Установлена последняя версия ${installed || app.getVersion()} (на сервере ${manifest?.version ?? "?"}).`).finally(() => { updateCheck = undefined; });
      return timeout(updateCheck, "Канал обновлений не ответил за 15 секунд.");
    }
    const portableDir = process.env.PORTABLE_EXECUTABLE_DIR;
    const adjacent = join(portableDir || dirname(app.getPath("exe")), updateCatalog);
    const bundled = join(app.isPackaged ? process.resourcesPath : join(directory, "../dist-updates"), updateCatalog);
    if (!updateCheck) updateCheck = checkLocalUpdates(app.getVersion(), adjacent, bundled).finally(() => { updateCheck = undefined; });
    return timeout(updateCheck, "Каталог обновлений не ответил за 15 секунд.");
  },
  "install-update": async () => {
    if (!availableUpdate) throw new Error("Сначала проверь обновления.");
    const installDir = process.env.PORTABLE_EXECUTABLE_DIR;
    if (!installDir) throw new Error("Автообновление работает в переносной версии. Скачай новую версию вручную.");
    if (installing) return "Обновление уже скачивается.";
    installing = true;
    try {
      const update = availableUpdate;
      const started = Date.now();
      let sent = 0;
      const { file: zip, kind } = await downloadUpdate(net.fetch as typeof fetch, update, app.getVersion(), app.getPath("temp"), {
        progress: (received, total) => {
          const now = Date.now();
          if (now - sent < 250 && received !== total) return;
          sent = now;
          const seconds = Math.max((now - started) / 1000, 0.001);
          window?.webContents.send("launcher:update-progress", { version: update.version, received, total, speed: received / seconds });
        },
      });
      log(`Update ${update.version} (${kind}) downloaded to ${zip} in ${Math.round((Date.now() - started) / 1000)} s; installing into ${installDir}`);
      runAfterExit("Partisans 1941 update", installScript(zip, installDir, stableExeName));
      setTimeout(() => {
        void afterExitStarted.then(() => {
          try { if (service instanceof SteamLobbyService) service.close(); } catch (failure) { log(String(failure)); }
          app.exit(0);
        });
      }, 300);
      return `Версия ${update.version} скачана. Лаунчер перезапустится.`;
    } catch (failure) {
      installing = false;
      throw failure;
    }
  },
  settings: value => {
    if (value && typeof value === "object") {
      if (typeof value.updateUrl === "string") settings.set("updateUrl", value.updateUrl.trim() ? manifestUrl(value.updateUrl) : "");
      if (typeof value.volume === "number" && value.volume >= 0 && value.volume <= 100) settings.set("volume", value.volume);
      if (["ru", "en"].includes(value.language)) settings.set("language", value.language);
      if (["Любой", "Европа", "Азия"].includes(value.region)) settings.set("region", value.region);
      if (zooms.includes(value.zoom)) { settings.set("zoom", value.zoom); window?.webContents.setZoomFactor(value.zoom); }
      if (themes.includes(value.theme)) settings.set("theme", value.theme);
      if (backgrounds.includes(value.background) && (value.background !== "custom" || existsSync(backgroundFile()))) settings.set("background", value.background);
      if (typeof value.dim === "number" && value.dim >= 0 && value.dim <= 90) settings.set("dim", Math.round(value.dim));
      if (typeof value.motion === "boolean") settings.set("motion", value.motion);
      if (typeof value.discord === "string") {
        if (value.discord.trim() && !cleanDiscord(value.discord)) throw new Error("Нужна ссылка-приглашение вида https://discord.gg/…");
        settings.set("discord", cleanDiscord(value.discord) ?? "");
      }
    }
    return currentSettings();
  },
  // Custom background: the picture is copied into the launcher's own folder and shown as a data URL.
  "pick-background": async () => {
    const picked = await dialog.showOpenDialog(window!, { title: "Фон лаунчера", properties: ["openFile"],
      filters: [{ name: "Картинки", extensions: Object.keys(imageTypes) }] });
    if (picked.canceled || !picked.filePaths[0]) return "";
    const source = picked.filePaths[0];
    const extension = source.split(".").pop()!.toLowerCase();
    if (!imageTypes[extension]) throw new Error("Подойдёт картинка PNG, JPG, WEBP или GIF.");
    if (statSync(source).size > 20 * 1024 * 1024) throw new Error("Картинка больше 20 МБ, выбери поменьше.");
    copyFileSync(source, backgroundFile());
    settings.set("backgroundType", imageTypes[extension]);
    settings.set("background", "custom");
    return "Фон заменён.";
  },
  "background-image": () => {
    if (settings.get("background") !== "custom" || !existsSync(backgroundFile())) return "";
    return `data:${settings.get("backgroundType")};base64,${readFileSync(backgroundFile()).toString("base64")}`;
  },
  "reset-look": () => {
    for (const [key, value] of Object.entries({ theme: "brass", background: "camp", dim: 30, motion: true, zoom: 1 })) (settings as unknown as Store).set(key, value);
    rmSync(backgroundFile(), { force: true });
    window?.webContents.setZoomFactor(1);
    return currentSettings();
  },
  window: action => {
    if (action === "close") window?.close();
    if (action === "minimize") window?.minimize();
    if (action === "maximize") { if (window?.isFullScreen()) window.setFullScreen(false); else if (window?.isMaximized()) window.unmaximize(); else window?.maximize(); }
    if (action === "fullscreen") window?.setFullScreen(!window.isFullScreen());
    return { maximized: Boolean(window?.isMaximized()), fullscreen: Boolean(window?.isFullScreen()) };
  },
};

function inviteFromArgs(argv: string[]) {
  const index = argv.indexOf("+connect_lobby");
  if (index >= 0 && /^\d{1,20}$/.test(argv[index + 1] ?? "")) joining = argv[index + 1];
}

if (!app.requestSingleInstanceLock()) app.quit();
else {
  if (!mock) {
    try { steamworks.electronEnableSteamOverlay(); } catch { /* Steam still has a useful offline screen. */ }
  }
  inviteFromArgs(process.argv);
  app.on("second-instance", (_event, argv) => {
    inviteFromArgs(argv);
    if (joining) window?.webContents.send("launcher:invite-received", joining);
    window?.restore();
    window?.focus();
  });
  app.whenReady().then(async () => {
    stateDir = join(app.getPath("userData"), "logs");
    mkdirSync(stateDir, { recursive: true });
    logPath = join(stateDir, "launcher.log");
    log(`Launcher ${app.getVersion()} started: appId=${process.env.PARTISANS_TEST_APP_ID ?? "-"}${appIdDefaulted ? " (default)" : ""}, handoff=${process.env.PARTISANS_STEAM_HANDOFF === "1"}, handoffFile=${Boolean(process.env.PARTISANS_HANDOFF_FILE)}, coopFolder=${coopAvailable()}`);
    initialize();
    // Steam callbacks alone are not enough: also poll the lobby for the host's launch signal.
    if (!mock) setInterval(() => { try { followHostLaunch(); } catch (failure) { log(String(failure)); } }, 1000);
    for (const [name, handler] of Object.entries(commands)) {
      ipcMain.handle("launcher:" + name, async (event, value) => {
        if (event.sender !== window?.webContents || event.senderFrame !== window.webContents.mainFrame) throw new Error("Неверный источник команды.");
        try { return await handler(value); } catch (failure) { log(String(failure)); throw failure; }
      });
    }
    const bounds = settings.get("window") as Electron.Rectangle | undefined;
    window = new BrowserWindow({ ...bounds, width: bounds?.width ?? 1280, height: bounds?.height ?? 800,
      minWidth: 1100, minHeight: 700, frame: false, show: false, backgroundColor: "#151a13",
      icon: join(directory, "../dist/icon.png"), title: "Партизаны 1941 · Кооператив",
      webPreferences: { preload: join(directory, "preload.cjs"), contextIsolation: true, nodeIntegration: false, sandbox: true } });
    window.webContents.setWindowOpenHandler(() => ({ action: "deny" }));
    window.webContents.on("will-navigate", event => event.preventDefault());
    window.webContents.setZoomFactor(settings.get("zoom"));
    window.on("close", () => { if (!smoke) { settings.set("window", window!.getNormalBounds()); settings.set("maximized", window!.isMaximized()); } });
    window.once("ready-to-show", () => { if (!smoke) { if (settings.get("maximized")) window?.maximize(); window?.show(); } });
    const sendFrame = () => window?.webContents.send("launcher:frame", { maximized: window.isMaximized(), fullscreen: window.isFullScreen() });
    for (const name of ["maximize", "unmaximize", "enter-full-screen", "leave-full-screen"] as const) window.on(name as "maximize", sendFrame);
    // F11: full screen, Esc leaves it.
    window.webContents.on("before-input-event", (event, input) => {
      if (input.type !== "keyDown") return;
      if (input.key === "F11") { event.preventDefault(); window?.setFullScreen(!window.isFullScreen()); }
      else if (input.key === "Escape" && window?.isFullScreen()) { event.preventDefault(); window.setFullScreen(false); }
    });
    if (!mock && !smoke && !process.argv.includes("--no-update")) {
      setTimeout(() => { lookForUpdate().catch(failure => log("Update check failed: " + String(failure))); }, 4000);
    }
    if (!smoke) setTimeout(() => { collectNewLogs().catch(failure => log("Collecting logs failed: " + String(failure))); }, 6000);
    await window.loadFile(join(directory, "../dist/index.html"));
    if (smoke) {
      await new Promise(resolve => setTimeout(resolve, 750));
      const result = await window.webContents.executeJavaScript(`(async () => {
        const api=window.launcher, state=await api.state(), list=await api.list();
        const until=async condition=>{
          for(let index=0; index<30; index++) {
            if(await condition()) return true;
            await new Promise(resolve=>setTimeout(resolve,50));
          }
          return false;
        };
        const launch=document.querySelector('.launch-game');
        if(!launch?.disabled) throw new Error('Launch should be disabled before creating a lobby.');
        const campaign=document.querySelector('.campaign-mode');
        campaign.click();
        if(!await until(()=>campaign.getAttribute('aria-pressed')==='true')) throw new Error('Campaign selection did not update.');
        document.querySelector('.deploy').click();
        if(!await until(async()=> (await api.lobby())?.owner)) throw new Error('Campaign lobby was not created.');
        if((await api.lobby()).mission.id !== 'campaign') throw new Error('Lobby contains the wrong mode.');
        if((await api.lobby()).coopMode !== 'mirror') throw new Error('New lobbies should use the own-squad mode.');
        [...document.querySelectorAll('.coop-mode')][1].click();
        if(!await until(async()=>(await api.lobby())?.coopMode==='join')) throw new Error('Host could not switch the co-op mode.');
        await until(()=>!document.querySelector('.toast .belt') && !document.querySelectorAll('.coop-mode')[0].disabled);
        [...document.querySelectorAll('.coop-mode')][0].click();
        if(!await until(async()=>(await api.lobby())?.coopMode==='mirror')) throw new Error('Host could not switch back to own squads.');
        if(!document.querySelector('.discord-button')) throw new Error('Discord button missing.');
        await api.invite('f1');
        const readyButton=()=>[...document.querySelectorAll('.actions button')].find(button=>button.textContent==='Готов'&&!button.disabled);
        if(!await until(readyButton) || !launch.disabled) throw new Error('Launch should be disabled with only one ready player.');
        readyButton().click();
        if(!await until(()=>!launch.disabled)) throw new Error('Launch stayed disabled with two ready players.');
        launch.click();
        if(!await until(()=>document.body.textContent.includes('Демо: отряд готов к запуску.'))) throw new Error('Mock launch was not confirmed.');
        document.querySelector('.check-updates').click();
        if(!await until(()=>document.querySelector('.toast')?.textContent.includes('Текущая версия'))) throw new Error('The update check did not display the installed version.');
        document.querySelector('[aria-label="Настройки"]').click();
        if(!await until(()=>document.querySelector('.swatch'))) throw new Error('Appearance settings did not open.');
        [...document.querySelectorAll('.swatch')][1].click();
        if(!await until(()=>document.querySelector('.app').classList.contains('theme-red'))) throw new Error('Theme preview did not apply.');
        document.querySelector('.dialog .panel-title button').click();
        if(!await until(()=>document.querySelector('.app').classList.contains('theme-brass') && !document.querySelector('.swatch'))) throw new Error('Closing settings did not undo the preview.');
        const frame=await api.windowAction('maximize');
        if(!frame || typeof frame.maximized!=='boolean') throw new Error('Maximize did not report the window state.');
        await api.windowAction('maximize');
        await api.leave();
        const joined=await api.join('1');
        const settings=await api.settings();
                return Boolean(document.querySelector('h1') && state.mock && list.length === 4 && joined.id === '1' && settings.zoom);
      })()`);
      if (result && process.env.PARTISANS_SMOKE_SCREENSHOT) {
        window.showInactive(); await new Promise(resolve => setTimeout(resolve, 600));
        writeFileSync(process.env.PARTISANS_SMOKE_SCREENSHOT, (await window.webContents.capturePage()).toPNG());
      }
      console.log("Electron mock smoke test:", result ? "PASS" : "FAIL");
      app.exit(result ? 0 : 1);
    }
  }).catch(failure => { log(String(failure)); if (smoke) { console.error(failure); app.exit(1); } else dialog.showErrorBox("Ошибка запуска", "Не удалось открыть лаунчер. Проверь журнал приложения."); });
  app.on("before-quit", () => { if (service instanceof SteamLobbyService) service.close(); });
  app.on("window-all-closed", () => app.quit());
  process.on("uncaughtException", failure => { log(String(failure)); window?.webContents.send("launcher:invite-received", ""); });
}
