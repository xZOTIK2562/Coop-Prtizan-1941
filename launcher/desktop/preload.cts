import { contextBridge, ipcRenderer } from "electron";

const request = (name: string, value?: unknown) => ipcRenderer.invoke(name, value);
contextBridge.exposeInMainWorld("launcher", {
  state: () => request("launcher:state"),
  retry: () => request("launcher:retry"),
  demo: () => request("launcher:demo"),
  list: () => request("launcher:list"),
  create: (value: unknown) => request("launcher:create", value),
  join: (id: string) => request("launcher:join", id),
  onInvite: (listener: (id: string) => void) => {
    const handler = (_event: unknown, id: string) => listener(id);
    ipcRenderer.on("launcher:invite-received", handler);
    return () => ipcRenderer.removeListener("launcher:invite-received", handler);
  },
  onLobbyChanged: (listener: () => void) => {
    const handler = () => listener();
    ipcRenderer.on("launcher:lobby-changed", handler);
    return () => ipcRenderer.removeListener("launcher:lobby-changed", handler);
  },
  onNotice: (listener: (text: string) => void) => {
    const handler = (_event: unknown, text: string) => listener(text);
    ipcRenderer.on("launcher:notice", handler);
    return () => ipcRenderer.removeListener("launcher:notice", handler);
  },
  onFrame: (listener: (frame: { maximized: boolean; fullscreen: boolean }) => void) => {
    const handler = (_: unknown, frame: { maximized: boolean; fullscreen: boolean }) => listener(frame);
    ipcRenderer.on("launcher:frame", handler);
    return () => ipcRenderer.removeListener("launcher:frame", handler);
  },
  onUpdate: (listener: (update: { version: string; notes?: string }) => void) => {
    const handler = (_event: unknown, update: { version: string; notes?: string }) => listener(update);
    ipcRenderer.on("launcher:update-available", handler);
    return () => ipcRenderer.removeListener("launcher:update-available", handler);
  },
  onUpdateProgress: (listener: (progress: { version: string; received: number; total: number; speed: number }) => void) => {
    const handler = (_event: unknown, progress: { version: string; received: number; total: number; speed: number }) => listener(progress);
    ipcRenderer.on("launcher:update-progress", handler);
    return () => ipcRenderer.removeListener("launcher:update-progress", handler);
  },
  installUpdate: () => request("launcher:install-update"),
  lobby: () => request("launcher:lobby"),
  ready: () => request("launcher:ready"),
  leave: () => request("launcher:leave"),
  invite: (id?: string) => request("launcher:invite", id),
  friends: () => request("launcher:friends"),
  overlay: () => request("launcher:overlay"),
  play: () => request("launcher:play"),
  logs: () => request("launcher:logs"),
  collectLogs: () => request("launcher:collect-logs"),
  saveLog: () => request("launcher:save-log"),
  settings: (value?: unknown) => request("launcher:settings", value),
  updates: () => request("launcher:updates"),
  coopMode: (mode: string) => request("launcher:coop-mode", mode),
  profile: () => request("launcher:profile"),
  discord: () => request("launcher:discord"),
  pickBackground: () => request("launcher:pick-background"),
  backgroundImage: () => request("launcher:background-image"),
  resetLook: () => request("launcher:reset-look"),
  windowAction: (action: string) => request("launcher:window", action),
});
