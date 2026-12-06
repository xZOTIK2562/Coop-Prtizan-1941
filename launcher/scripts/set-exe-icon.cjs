// electron-builder afterPack hook: puts build/icon.ico and the version into the Windows exe.
// electron-builder does this through rcedit, which needs Wine on Linux; resedit is plain JavaScript.
const { readFileSync, writeFileSync } = require("node:fs");
const { join } = require("node:path");

exports.default = async function setExeIcon(context) {
  if (context.electronPlatformName !== "win32") return;
  const ResEdit = await import("resedit");
  const { NtExecutable, NtExecutableResource, Resource, Data } = ResEdit;
  const exePath = join(context.appOutDir, `${context.packager.appInfo.productFilename}.exe`);
  const exe = NtExecutable.from(readFileSync(exePath), { ignoreCert: true });
  const resources = NtExecutableResource.from(exe);
  const icon = Data.IconFile.from(readFileSync(join(context.packager.info.buildResourcesDir, "icon.ico")));
  for (const group of Resource.IconGroupEntry.fromEntries(resources.entries)) {
    Resource.IconGroupEntry.replaceIconsForResource(resources.entries, group.id, group.lang, icon.icons.map(item => item.data));
  }
  const version = context.packager.appInfo.version;
  const [info] = Resource.VersionInfo.fromEntries(resources.entries);
  if (info) {
    const parts = version.split(".").map(Number);
    info.setFileVersion(parts[0], parts[1], parts[2], 0, 1033);
    info.setProductVersion(parts[0], parts[1], parts[2], 0, 1033);
    info.setStringValues({ lang: 1033, codepage: 1200 }, {
      ProductName: "Партизаны 1941 · Кооператив", FileDescription: "Партизаны 1941 · Кооператив (фанатский лаунчер)",
      OriginalFilename: "Партизаны 1941.exe", CompanyName: "Fan co-op project",
    });
    info.outputToResourceEntries(resources.entries);
  }
  resources.outputResource(exe);
  writeFileSync(exePath, Buffer.from(exe.generate()));
  console.log(`  • icon and version written into ${exePath}`);
};
