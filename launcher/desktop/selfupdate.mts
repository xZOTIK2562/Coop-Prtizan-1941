import { createHash } from "node:crypto";
import { open, rm } from "node:fs/promises";
import { join } from "node:path";
import semver from "semver";

/**
 * Self-update for the portable launcher and its Coop folder.
 *
 * The channel is an HTTPS address of a small JSON manifest, for example a GitHub release asset:
 *   https://github.com/<owner>/<repo>/releases/latest/download/latest.json
 * Manifest:
 *   { "version": "1.8.0", "url": "https://…/Partisans-1941-Coop-1.8.0.zip", "sha512": "<hex>", "size": 99751711,
 *     "launcher": "1.8.0", "mod": { "url": "https://…/Partisans-1941-Coop-mod-1.8.0.zip", "sha512": "<hex>", "size": 80000 },
 *     "notes": "…" }
 * url is the full bundle that is handed out by hand: "Партизаны 1941.exe", latest.yml and Coop\. Launchers before 1.7.1
 * only know this one. launcher is the version of the exe inside it; a launcher that is at least that new downloads
 * only mod: latest.yml and Coop\, a few kilobytes instead of a hundred megabytes.
 */
export type UpdatePart = { url: string; sha512: string; size?: number };
export type UpdateManifest = UpdatePart & { version: string; notes?: string; launcher?: string; mod?: UpdatePart };
export type UpdateDownload = { part: UpdatePart; kind: "mod" | "full" };

const manifestLimit = 64 * 1024;
const bundleLimit = 400 * 1024 * 1024;

function httpsUrl(value: unknown, what: string) {
  if (typeof value !== "string") throw new Error(`В манифесте обновления нет ${what}.`);
  const url = new URL(value);
  if (url.protocol !== "https:" || url.username || url.password) throw new Error(`${what} должен быть HTTPS-адресом без логина.`);
  return url.href;
}

function updatePart(data: Record<string, unknown>, what: string): UpdatePart {
  if (typeof data.sha512 !== "string" || !/^[0-9a-f]{128}$/i.test(data.sha512)) throw new Error(`В манифесте обновления нет sha512 (${what}).`);
  const size = typeof data.size === "number" && Number.isSafeInteger(data.size) && data.size > 0 && data.size <= bundleLimit ? data.size : undefined;
  return { url: httpsUrl(data.url, what), sha512: data.sha512.toLowerCase(), ...(size ? { size } : {}) };
}

export function manifestUrl(channel: string) {
  const url = new URL(channel.trim());
  if (url.protocol !== "https:" || url.username || url.password || url.hash) {
    throw new Error("Канал обновлений должен быть HTTPS-адресом файла latest.json.");
  }
  if (!url.pathname.endsWith(".json")) url.pathname = url.pathname.replace(/\/?$/, "/latest.json");
  return url.href;
}

export function parseManifest(text: string): UpdateManifest {
  if (text.length > manifestLimit) throw new Error("Манифест обновления слишком большой.");
  let data: Record<string, unknown>;
  try { data = JSON.parse(text); } catch { throw new Error("Манифест обновления повреждён."); }
  if (!data || typeof data !== "object") throw new Error("Манифест обновления повреждён.");
  if (typeof data.version !== "string" || !semver.valid(data.version)) throw new Error("В манифесте обновления нет корректной версии.");
  const manifest: UpdateManifest = { version: data.version, ...updatePart(data, "адрес архива"),
    notes: typeof data.notes === "string" ? data.notes.slice(0, 500) : undefined };
  // The quick path is optional: anything wrong with it only means the full bundle is downloaded.
  if (typeof data.launcher === "string" && semver.valid(data.launcher) && data.mod && typeof data.mod === "object") {
    try { manifest.mod = updatePart(data.mod as Record<string, unknown>, "архив мода"); manifest.launcher = data.launcher; }
    catch { /* full bundle only */ }
  }
  return manifest;
}

export async function fetchManifest(fetcher: typeof fetch, channel: string): Promise<UpdateManifest> {
  const response = await fetcher(manifestUrl(channel), { cache: "no-store" });
  if (!response.ok) throw new Error(`Канал обновлений ответил ${response.status}.`);
  return parseManifest(await response.text());
}

export function isNewer(manifest: UpdateManifest, current: string) {
  return semver.gt(manifest.version, current);
}

/** The mod archive when this launcher is already the one in the bundle, otherwise the whole bundle. */
export function pickDownload(manifest: UpdateManifest, launcherVersion: string): UpdateDownload {
  if (manifest.mod && manifest.launcher && semver.valid(launcherVersion) && semver.gte(launcherVersion, manifest.launcher)) {
    return { part: manifest.mod, kind: "mod" };
  }
  return { part: manifest, kind: "full" };
}

export type DownloadOptions = {
  /** Called with the bytes received so far and the expected total (0 when the server does not say). */
  progress?: (received: number, total: number) => void;
  /** No data for this long counts as a broken connection. */
  stallMs?: number;
  /** How many times one download is started or resumed before giving up. */
  attempts?: number;
  /** Pause before attempt n is n * retryMs. */
  retryMs?: number;
};

class FatalDownload extends Error {}

function stalled<T>(promise: Promise<T>, ms: number, onStall: () => void) {
  let timer: NodeJS.Timeout | undefined;
  return Promise.race([
    promise,
    new Promise<never>((_, reject) => { timer = setTimeout(() => { onStall(); reject(new Error("загрузка остановилась")); }, ms); }),
  ]).finally(() => clearTimeout(timer));
}

/**
 * Downloads one part straight into file, checks its size and sha512. A dropped or stalled connection is resumed
 * with a Range request from the bytes already written; a server that ignores Range sends the file again from the start.
 */
export async function downloadPart(fetcher: typeof fetch, part: UpdatePart, file: string, options: DownloadOptions = {}) {
  const { progress = () => {}, stallMs = 45_000, attempts = 6, retryMs = 2_000 } = options;
  let hash = createHash("sha512");
  let received = 0;
  let total = part.size ?? 0;
  let lastError: unknown;
  const out = await open(file, "w");
  try {
    for (let attempt = 1; attempt <= attempts; attempt++) {
      if (attempt > 1) await new Promise(resolve => setTimeout(resolve, retryMs * (attempt - 1)));
      const controller = new AbortController();
      let reader: ReadableStreamDefaultReader<Uint8Array> | undefined;
      const abort = () => { controller.abort(); void reader?.cancel().catch(() => {}); };
      try {
        const headers: Record<string, string> = received ? { Range: `bytes=${received}-` } : {};
        const response = await stalled(fetcher(part.url, { cache: "no-store", headers, signal: controller.signal }), stallMs, abort);
        if (response.status === 416 && total && received === total) { void response.body?.cancel().catch(() => {}); lastError = undefined; break; }
        if (!response.ok || !response.body) {
          const message = `Архив обновления не скачался (${response.status}).`;
          void response.body?.cancel().catch(() => {});
          if (response.status >= 400 && response.status < 500 && ![408, 425, 429].includes(response.status)) throw new FatalDownload(message);
          throw new Error(message);
        }
        const range = response.headers.get("content-range");
        const resumed = received > 0 && response.status === 206 && (range ? range.startsWith(`bytes ${received}-`) : false);
        if (!resumed) {
          if (received) { hash = createHash("sha512"); received = 0; await out.truncate(0); }
          if (response.status === 206) throw new Error("Сервер прислал не тот кусок архива.");
        }
        const length = Number(response.headers.get("content-length") ?? 0);
        if (length > 0) total = received + length;
        if (total > bundleLimit) throw new FatalDownload("Архив обновления слишком большой.");
        progress(received, total);
        reader = (response.body as ReadableStream<Uint8Array>).getReader();
        for (;;) {
          const { done, value } = await stalled(reader.read(), stallMs, abort);
          if (done) break;
          if (received + value.length > bundleLimit) throw new FatalDownload("Архив обновления слишком большой.");
          await out.write(value, 0, value.length, received);
          hash.update(value);
          received += value.length;
          progress(received, total);
        }
        if (total && received < total) throw new Error("связь оборвалась");
        lastError = undefined;
        break;
      } catch (failure) {
        abort();
        lastError = failure;
        if (failure instanceof FatalDownload) break;
      }
    }
  } finally {
    await out.close();
  }
  try {
    if (lastError instanceof FatalDownload) throw new Error(lastError.message);
    if (lastError !== undefined) {
      const reason = lastError instanceof Error ? lastError.message : String(lastError);
      throw new Error(`Обновление не скачалось: ${reason}. Попробуй позже или скачай архив вручную: ${part.url}`);
    }
    if (part.size && received !== part.size) throw new Error("Архив обновления повреждён: не совпал размер.");
    if (hash.digest("hex") !== part.sha512) throw new Error("Архив обновления повреждён: не совпала контрольная сумма.");
  } catch (failure) {
    await rm(file, { force: true });
    throw failure;
  }
  return file;
}

/** Downloads the right part of the update into the temp folder. */
export async function downloadUpdate(fetcher: typeof fetch, manifest: UpdateManifest, launcherVersion: string, temp: string,
    options: DownloadOptions = {}) {
  const choice = pickDownload(manifest, launcherVersion);
  const file = join(temp, `partisans-update-${manifest.version}-${choice.kind}-${Date.now()}.zip`);
  await downloadPart(fetcher, choice.part, file, options);
  return { file, kind: choice.kind };
}

const psQuote = (value: string) => "'" + value.replace(/'/g, "''") + "'";

/**
 * PowerShell that runs after the launcher has exited: unpacks the bundle over the install folder
 * (Coop\LauncherData and other local files stay), then starts the new launcher.
 */
export function installScript(zip: string, installDir: string, exeName: string) {
  return [
    `Write-Host 'Устанавливаем обновление лаунчера...'`,
    `$zip = ${psQuote(zip)}`,
    `$dest = ${psQuote(installDir)}`,
    `$unpacked = Join-Path $env:TEMP ('partisans-update-' + [guid]::NewGuid().ToString('N'))`,
    `Expand-Archive -LiteralPath $zip -DestinationPath $unpacked -Force`,
    // The portable wrapper may still hold the exe for a moment after the app exits.
    `for ($try = 1; $try -le 20; $try++) {`,
    `  try {`,
    `    Get-ChildItem -LiteralPath $unpacked | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $dest -Recurse -Force -ErrorAction Stop }`,
    `    break`,
    `  } catch { if ($try -eq 20) { throw }; Start-Sleep -Seconds 1 }`,
    `}`,
    `Remove-Item -LiteralPath $unpacked -Recurse -Force -ErrorAction SilentlyContinue`,
    `Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue`,
    `Get-ChildItem -LiteralPath $dest -Recurse -File -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue`,
    `Write-Host 'Готово. Запускаем новую версию.'`,
    `Start-Process -FilePath (Join-Path $dest ${psQuote(exeName)}) -WorkingDirectory $dest`,
  ].join("\r\n");
}
