import { createReadStream } from "node:fs";
import semver from "semver";
import { parse } from "yaml";

const manifestLimit = 64 * 1024;
export const updateCatalog = "latest.yml";

export function updateChannel(value: string) {
  if (!value.trim()) return "";
  let url: URL;
  try { url = new URL(value.trim()); }
  catch { throw new Error("Укажи HTTPS-адрес файла latest.yml или папки с ним."); }
  if (url.protocol !== "https:" || url.username || url.password || url.hash) {
    throw new Error("Канал обновлений должен использовать HTTPS. Укажи адрес без логина, пароля и якоря.");
  }
  if (url.pathname.endsWith(`/${updateCatalog}`)) url.pathname = url.pathname.slice(0, -updateCatalog.length);
  else if (!url.pathname.endsWith("/")) url.pathname += "/";
  return url.href;
}

export async function localVersion(file: string) {
  const chunks: Buffer[] = [];
  try {
    for await (const chunk of createReadStream(file, { end: manifestLimit })) chunks.push(chunk);
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return undefined;
    throw error;
  }
  const data = Buffer.concat(chunks);
  if (data.length > manifestLimit) throw new Error("Файл каталога latest.yml слишком большой.");

  let latest: unknown;
  try { latest = parse(data.toString("utf8"), { maxAliasCount: 0 }); }
  catch { throw new Error("Файл каталога latest.yml повреждён."); }
  if (!latest || typeof latest !== "object" || !("version" in latest) ||
      typeof latest.version !== "string" || !semver.valid(latest.version)) {
    throw new Error("В каталоге latest.yml отсутствует корректная версия.");
  }
  return latest.version;
}

export async function checkLocalUpdates(current: string, adjacent: string, bundled: string) {
  const latest = await localVersion(adjacent);
  if (latest) {
    return semver.gt(latest, current)
      ? `В локальном каталоге доступна версия ${latest}. Текущая версия ${current}.`
      : `В локальном каталоге обновлений нет. Текущая версия ${current}.`;
  }
  const bundledVersion = await localVersion(bundled);
  if (!bundledVersion) throw new Error("Каталог latest.yml не найден. Укажи HTTPS-канал в настройках.");
  return `Текущая версия ${current}. Проверен встроенный каталог. Для поиска новых выпусков через интернет укажи канал обновлений в настройках.`;
}

export async function checkOnlineUpdates(current: string, channel: string) {
  const { default: updater } = await import("electron-updater");
  const { autoUpdater } = updater;
  autoUpdater.autoDownload = false;
  autoUpdater.autoInstallOnAppQuit = false;
  autoUpdater.allowDowngrade = false;
  autoUpdater.setFeedURL({ provider: "generic", url: updateChannel(channel) });
  const result = await autoUpdater.checkForUpdates();
  if (!result) throw new Error("Сетевой каталог доступен в собранной версии лаунчера.");
  return result.isUpdateAvailable
    ? `На сервере доступна версия ${result.updateInfo.version}. Текущая версия ${current}.`
    : `На сервере обновлений нет. Текущая версия ${current}.`;
}
