import { createHash } from "node:crypto";
import { writeFile } from "node:fs/promises";
import { join } from "node:path";
import semver from "semver";

/**
 * Self-update for the portable launcher and its Coop folder.
 *
 * The channel is an HTTPS address of a small JSON manifest, for example a GitHub release asset:
 *   https://github.com/<owner>/<repo>/releases/latest/download/latest.json
 * Manifest: { "version": "1.2.1", "url": "https://…/Partisans-1941-Coop-1.2.1.zip", "sha512": "<hex>", "notes": "…" }
 * The zip is the same bundle that is handed out by hand: "Партизаны 1941.exe", latest.yml and Coop\.
 */
export type UpdateManifest = { version: string; url: string; sha512: string; notes?: string };

const manifestLimit = 64 * 1024;
const bundleLimit = 400 * 1024 * 1024;

function httpsUrl(value: unknown, what: string) {
  if (typeof value !== "string") throw new Error(`В манифесте обновления нет ${what}.`);
  const url = new URL(value);
  if (url.protocol !== "https:" || url.username || url.password) throw new Error(`${what} должен быть HTTPS-адресом без логина.`);
  return url.href;
}

export function manifestUrl(channel: string) {
  const url = new URL(channel.trim());
  if (url.protocol !== "https:" || url.username || url.password || url.hash) {
    throw new Error("Канал обновлений должен быть HTTPS-адресом файла latest.json.");
  }
  if (!url.pathname.endsWith(".json")) url.pathname = url.pathname.replace(/\/?$/, "/latest.json");
  return url.href;
}

export async function fetchManifest(fetcher: typeof fetch, channel: string): Promise<UpdateManifest> {
  const response = await fetcher(manifestUrl(channel), { cache: "no-store" });
  if (!response.ok) throw new Error(`Канал обновлений ответил ${response.status}.`);
  const text = await response.text();
  if (text.length > manifestLimit) throw new Error("Манифест обновления слишком большой.");
  let data: Record<string, unknown>;
  try { data = JSON.parse(text); } catch { throw new Error("Манифест обновления повреждён."); }
  if (typeof data.version !== "string" || !semver.valid(data.version)) throw new Error("В манифесте обновления нет корректной версии.");
  if (typeof data.sha512 !== "string" || !/^[0-9a-f]{128}$/i.test(data.sha512)) throw new Error("В манифесте обновления нет sha512.");
  return {
    version: data.version, url: httpsUrl(data.url, "адрес архива"), sha512: data.sha512.toLowerCase(),
    notes: typeof data.notes === "string" ? data.notes.slice(0, 500) : undefined,
  };
}

export function isNewer(manifest: UpdateManifest, current: string) {
  return semver.gt(manifest.version, current);
}

/** Downloads the bundle, checks its sha512 and stores it in the temp folder. */
export async function downloadBundle(fetcher: typeof fetch, manifest: UpdateManifest, temp: string) {
  const response = await fetcher(manifest.url, { cache: "no-store" });
  if (!response.ok || !response.body) throw new Error(`Архив обновления не скачался (${response.status}).`);
  const declared = Number(response.headers.get("content-length") ?? 0);
  if (declared > bundleLimit) throw new Error("Архив обновления слишком большой.");
  const chunks: Buffer[] = [];
  let size = 0;
  const hash = createHash("sha512");
  for await (const chunk of response.body as unknown as AsyncIterable<Uint8Array>) {
    size += chunk.length;
    if (size > bundleLimit) throw new Error("Архив обновления слишком большой.");
    hash.update(chunk);
    chunks.push(Buffer.from(chunk));
  }
  if (hash.digest("hex") !== manifest.sha512) throw new Error("Архив обновления повреждён: не совпала контрольная сумма.");
  const file = join(temp, `partisans-update-${manifest.version}-${Date.now()}.zip`);
  await writeFile(file, Buffer.concat(chunks));
  return file;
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
