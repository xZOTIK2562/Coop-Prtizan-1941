import React, { useEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import type { MissionStub } from "./types";
import { launchBlocker, type Room, type LobbyType } from "../desktop/lobbies.mjs";
import { version } from "../package.json";
import "./style.css";

type UpdateInfo = { version: string; notes?: string; size?: number; kind?: "mod" | "full" };
type UpdateProgress = { version: string; received: number; total: number; speed: number };
const number = (value: number) => value.toLocaleString("ru-RU", { maximumFractionDigits: 1 });
/** 70 КБ, 4,2 МБ: sizes for the update button and the download progress. */
function bytes(value: number) {
  return value < 1024 * 1024 ? `${number(Math.max(1, Math.ceil(value / 1024)))} КБ` : `${number(value / 1024 / 1024)} МБ`;
}
function downloadText(progress: UpdateProgress) {
  const parts = [progress.total ? `${bytes(progress.received)} из ${bytes(progress.total)}` : bytes(progress.received)];
  if (progress.speed > 0) parts.push(`${bytes(progress.speed)}/с`);
  if (progress.total && progress.speed > 0 && progress.received < progress.total) {
    const seconds = (progress.total - progress.received) / progress.speed;
    parts.push(seconds < 60 ? `осталось ~${Math.max(1, Math.round(seconds))} с` : `осталось ~${Math.round(seconds / 60)} мин`);
  }
  return parts.join(" · ");
}
type Theme = "brass" | "red" | "forest" | "steel" | "winter";
type Settings = { volume: number; language: "ru" | "en"; region: string; zoom: number; updateUrl: string;
  theme: Theme; background: "camp" | "dark" | "custom"; dim: number; motion: boolean; coopMode: CoopMode; discord: string; discordDefault?: string; updateDefault?: string };
type CoopMode = "mirror" | "join";
const coopModes: { key: CoopMode; label: string; hint: string }[] = [
  { key: "mirror", label: "У каждого свой отряд", hint: "Оба игрока начинают одну и ту же миссию у себя. У каждого живой Зорин, свои задания и подсказки; враги идут от хоста, отряд каждого виден у другого." },
  { key: "join", label: "Вход в игру хоста · эксперимент", hint: "Друг входит в игру хоста через движок. Сюжет, задания и туман войны у друга работают плохо." },
];
function Avatar({ url, name, className }: { url?: string; name?: string; className: string }) {
  return <div className={className}>{url ? <img src={url} alt="" draggable={false} /> : (name?.slice(0, 1) ?? "♟")}</div>;
}
type Frame = { maximized: boolean; fullscreen: boolean };
const themes: { key: Theme; ru: string; en: string; color: string }[] = [
  { key: "brass", ru: "Латунь", en: "Brass", color: "#c9a227" }, { key: "red", ru: "Красная звезда", en: "Red star", color: "#c0503a" },
  { key: "forest", ru: "Лесной", en: "Forest", color: "#8fae55" }, { key: "steel", ru: "Сталь", en: "Steel", color: "#8fa3b5" },
  { key: "winter", ru: "Зима", en: "Winter", color: "#b9d4e6" },
];
const zooms = [0.8, 0.9, 1, 1.1, 1.2, 1.35, 1.5];
const defaultSettings: Settings = { volume: 70, language: "ru", region: "Любой", zoom: 1, updateUrl: "", theme: "brass", background: "camp", dim: 30, motion: true,
  coopMode: "mirror", discord: "" };
type Profile = { name: string; level?: number; id: string; ownsGame?: boolean; avatar?: string };
type Status = { mock: boolean; error: string; launchClosesLobby: boolean; update?: UpdateInfo; profile: Profile | null;
  missions: MissionStub[]; invite?: string; friends: Friend[] };
type Friend = { id: string; name: string; status: "game" | "online" | "away" | "offline"; lobby?: string; avatar?: string };
const friendStatus = { game: "в Партизанах 1941", online: "в сети", away: "отошёл", offline: "не в сети" };
type Api = {
  state(): Promise<Status>; retry(): Promise<Status>; demo(): Promise<Status>; list(): Promise<Room[]>; lobby(): Promise<Room | null>;
  create(value: { mission: string; type: LobbyType; region: string; coopMode: CoopMode }): Promise<Room>; join(code: string): Promise<Room>;
  coopMode(mode: CoopMode): Promise<Room | null>; profile(): Promise<Profile | null>; discord(): Promise<void>;
  ready(): Promise<Room>; leave(): Promise<void>; invite(id?: string): Promise<void>;
  onInvite(listener: (code: string) => void): () => void; overlay(): Promise<void>; play(): Promise<string>;
  onLobbyChanged(listener: () => void): () => void; friends(): Promise<Friend[]>;
  onUpdate(listener: (update: UpdateInfo) => void): () => void; onUpdateProgress(listener: (progress: UpdateProgress) => void): () => void; installUpdate(): Promise<string>; onNotice(listener: (text: string) => void): () => void;
  logs(): Promise<void>; collectLogs(): Promise<string>; saveLog(): Promise<void>; settings(value?: Settings): Promise<Settings>;
  updates(): Promise<string>; windowAction(action: "minimize" | "close" | "maximize" | "fullscreen"): Promise<Frame | undefined>;
  onFrame(listener: (frame: Frame) => void): () => void; pickBackground(): Promise<string>; backgroundImage(): Promise<string>;
  resetLook(): Promise<Settings>;
};
declare global { interface Window { launcher: Api } }
const api = window.launcher;
const modes: { key: LobbyType; label: string }[] = [
  { key: "friends", label: "Друзья Steam" }, { key: "public", label: "Публичное лобби" }, { key: "invite", label: "По приглашению" },
];
const regions = ["Любой", "Европа", "Азия"];
const difficulty = ["Любая", "Низкая", "Средняя", "Высокая"];

function App() {
  const [status, setStatus] = useState<Status>();
  const [rooms, setRooms] = useState<Room[]>([]);
  const [lobby, setLobby] = useState<Room | null>(null);
  const mission = "campaign";
  const [mode, setMode] = useState<LobbyType>("friends");
  const [search, setSearch] = useState("");
  const [filterRegion, setFilterRegion] = useState("Любой");
  const [filterDifficulty, setFilterDifficulty] = useState("Любая");
  const [friendsOnly, setFriendsOnly] = useState(false);
  const [code, setCode] = useState("");
  const [incoming, setIncoming] = useState("");
  const [message, setMessage] = useState("");
  const [loading, setLoading] = useState(false);
  const [operation, setOperation] = useState("");
  const [settings, setSettings] = useState<Settings>(defaultSettings);
  const [frame, setFrame] = useState<Frame>({ maximized: false, fullscreen: false });
  const [backgroundImage, setBackgroundImage] = useState("");
  const [modal, setModal] = useState(false);
  const [muted, setMuted] = useState(false);
  const [friendList, setFriendList] = useState<Friend[]>([]);
  const [showOffline, setShowOffline] = useState(false);
  const [events, setEvents] = useState<string[]>([]);
  const [update, setUpdate] = useState<UpdateInfo>();
  const [download, setDownload] = useState<UpdateProgress>();
  const lastMembers = useRef<{ lobby: string; members: Map<string, string> } | null>(null);
  const polling = useRef(false);
  const readyBefore = useRef(new Map<string, boolean>());
  const busy = useRef(false);
  const root = useRef<HTMLDivElement>(null);
  const en = settings.language === "en";
  const t = (ru: string, english: string) => en ? english : ru;
  useEffect(() => {
    api.state().then(value => { setStatus(value); if (value.invite) setIncoming(value.invite); if (value.update) setUpdate(value.update); }).catch(e => setMessage(e.message));
    const stopUpdates = api.onUpdate(setUpdate);
    const stopProgress = api.onUpdateProgress(setDownload);
    api.settings().then(value => { setSettings({ ...defaultSettings, ...value }); setFrame(value as unknown as Frame); }).catch(() => undefined);
    api.backgroundImage().then(setBackgroundImage).catch(() => undefined);
    const stopFrame = api.onFrame(setFrame);
    const stopInvites = api.onInvite(id => id ? setIncoming(id) : setMessage("Что-то пошло не так. Открой журнал."));
    const stopLobbyUpdates = api.onLobbyChanged(() => { api.lobby().then(setLobby).catch(e => setMessage(clean(e))); });
    const stopNotices = api.onNotice(setMessage);
    return () => { stopInvites(); stopLobbyUpdates(); stopNotices(); stopUpdates(); stopProgress(); stopFrame(); };
  }, []);

  async function refresh() {
    if (polling.current) return;
    polling.current = true;
    setLoading(true);
    try { setLobby(await api.lobby()); setRooms(await api.list()); }
    catch (e) { setMessage(clean(e)); }
    finally { polling.current = false; setLoading(false); }
  }
  useEffect(() => {
    if (!status?.profile) return;
    void refresh();
    const timer = setInterval(() => { if (!busy.current && !document.hidden) void refresh(); }, 5000);
    return () => clearInterval(timer);
  }, [status?.profile?.id]);

  useEffect(() => {
    if (!status?.profile) return;
    const load = () => {
      if (document.hidden) return;
      api.friends().then(setFriendList).catch(() => undefined);
      // Steam sends avatars a moment after it is asked for them: pick ours up once it arrives.
      api.profile().then(profile => { if (profile?.avatar) setStatus(old => old && !old.profile?.avatar ? { ...old, profile } : old); }).catch(() => undefined);
    };
    load();
    const early = setTimeout(load, 2500);
    const timer = setInterval(load, 15000);
    return () => { clearInterval(timer); clearTimeout(early); };
  }, [status?.profile?.id]);

  // Lobby events: who joined, who left, who is ready.
  useEffect(() => {
    const now = new Map((lobby?.members ?? []).map(member => [member.id, member.name] as [string, string]));
    const previous = lastMembers.current;
    const ready = new Map((lobby?.members ?? []).map(member => [member.id, member.ready] as [string, boolean]));
    if (lobby && previous?.lobby === lobby.id) {
      const time = new Date().toLocaleTimeString("ru", { hour: "2-digit", minute: "2-digit" });
      const added: string[] = [];
      for (const [id, name] of now) if (!previous.members.has(id)) added.push(`${time} · ${name} вошёл в лобби`);
      for (const [id, name] of previous.members) if (!now.has(id)) added.push(`${time} · ${name} вышел из лобби`);
      for (const member of lobby.members ?? []) {
        const was = readyBefore.current.get(member.id);
        if (was !== undefined && was !== member.ready) added.push(`${time} · ${member.name} ${member.ready ? "готов" : "отменил готовность"}`);
      }
      if (added.length) {
        setEvents(list => [...added.reverse(), ...list].slice(0, 6));
        setMessage(added[0].split(" · ")[1]);
      }
    } else setEvents([]);
    lastMembers.current = lobby ? { lobby: lobby.id, members: now } : null;
    readyBefore.current = ready;
  }, [lobby]);

  async function act(label: string, task: () => Promise<unknown>) {
    if (busy.current) return;
    busy.current = true;
    setOperation(label);
    try { setMessage(""); const result = await task(); if (typeof result === "string") setMessage(result); }
    catch (e) { setMessage(clean(e)); }
    finally { busy.current = false; setOperation(""); }
  }
  function join(id: string) { return act("Подключаемся", async () => { setLobby(await api.join(id.trim())); setIncoming(""); }); }
  const visible = rooms.filter(item =>
    (!friendsOnly || item.type === "friends") && (filterDifficulty === "Любая" || item.mission.difficulty === filterDifficulty) &&
    (filterRegion === "Любой" || item.region === filterRegion) &&
    [item.host, item.mission.name, item.mission.map].join(" ").toLowerCase().includes(search.toLowerCase().trim()));
  const readyCount = lobby?.members?.filter(player => player.ready).length ?? 0;
  const launchMessage = launchBlocker(lobby);
  const campaign = lobby?.mission.id === "campaign";
  const launchHint = lobby?.launchedBy ? "Хост уже запустил кампанию. Нажми «Войти в игру хоста», и лаунчер запустит кооп-мод клиентом."
    : status?.launchClosesLobby && campaign ? "Лаунчер выйдет из лобби. Если рядом есть папка Coop, оба игрока войдут в кампанию через кооп-мод."
    : status?.launchClosesLobby ? "Лаунчер выйдет из Steam-лобби и передаст запуск игры в Steam."
    : campaign ? "Кампания открывается в игре. Для совместного входа нужен мод." : "Можно запустить установленную игру.";
  const player = lobby?.members?.find(member => member.id === status?.profile?.id);

  const custom = settings.background === "custom" && backgroundImage;
  const look = { "--shade": String(settings.dim / 100), ...(custom ? { "--scene": `url("${backgroundImage}")` } : {}) } as React.CSSProperties;
  async function closeSettings() { setSettings({ ...defaultSettings, ...await api.settings() }); setModal(false); }
  return <div className={`app theme-${settings.theme} bg-${custom ? "custom" : settings.background === "dark" ? "dark" : "camp"}${settings.motion ? "" : " still"}${frame.fullscreen ? " fullscreen" : ""}`} style={look} ref={root} onPointerMove={event => {
    if (!settings.motion || matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    root.current?.style.setProperty("--px", String((event.clientX / innerWidth - .5) * 10) + "px");
    root.current?.style.setProperty("--py", String((event.clientY / innerHeight - .5) * 7) + "px");
  }}>
    <div className="scenery" />
    <header className="titlebar" onDoubleClick={event => { if (!(event.target as HTMLElement).closest("button")) void api.windowAction("maximize"); }}>
      <div className="brand"><div className="star">★</div><div><h1>ПАРТИЗАНЫ <em>1941</em></h1>
        <p>{t("КООПЕРАТИВ · ФАН-ПРОЕКТ", "CO-OP · FAN PROJECT")}</p></div></div>
      <div className="account">
        <Avatar className="avatar" url={status?.profile?.avatar} name={status?.profile?.name ?? "S"} />
        <div><strong>{status?.profile?.name ?? "Steam"}</strong>
          <div className="network"><i className={status?.profile ? "on" : ""} /> {status?.mock ? "Демо" : status?.profile ? "Steam подключён" : "Нет соединения"} {status?.profile?.level !== undefined && <span> · {t("ур.", "lvl")} {status.profile.level}</span>}</div>
          {status?.profile?.ownsGame !== undefined && <small>{status.profile.ownsGame ? "Игра в библиотеке" : "Игра отсутствует в библиотеке"}</small>}</div>
        <button className="discord-button" title={t("Наш Discord-сервер", "Our Discord server")} onClick={() => void act("Открываем Discord", () => api.discord())}>
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 5.5C4 4.7 4.7 4 5.5 4h13c.8 0 1.5.7 1.5 1.5v9c0 .8-.7 1.5-1.5 1.5H10l-4.2 3.6c-.4.3-.8 0-.8-.4V16h0c-.6 0-1-.5-1-1.1z" fill="currentColor"/><circle cx="9" cy="10" r="1.4" fill="#2b2f23"/><circle cx="15" cy="10" r="1.4" fill="#2b2f23"/></svg>
          Discord</button>
        <button className="title-button" aria-label="Настройки" onClick={() => setModal(true)}>⚙</button>
        <button className="title-button" aria-label="Свернуть" onClick={() => void api.windowAction("minimize")}>−</button>
        <button className="title-button" aria-label={t("Во весь экран (F11)", "Full screen (F11)")} title={t("Во весь экран (F11)", "Full screen (F11)")}
          onClick={() => void api.windowAction("fullscreen").then(value => value && setFrame(value))}>⛶</button>
        <button className="title-button" aria-label={frame.maximized ? t("Восстановить", "Restore") : t("Развернуть", "Maximize")}
          title={frame.maximized ? t("Восстановить", "Restore") : t("Развернуть", "Maximize")}
          onClick={() => void api.windowAction("maximize").then(value => value && setFrame(value))}>{frame.maximized || frame.fullscreen ? "❐" : "□"}</button>
        <button className="title-button" aria-label="Закрыть" onClick={() => void api.windowAction("close")}>×</button>
      </div>
    </header>
    <main>
      <aside className="side">
        <button className="deploy" disabled={!status?.profile || !!operation} onClick={() => void act("Собираем отряд",
          async () => setLobby(await api.create({ mission, type: mode, region: settings.region, coopMode: settings.coopMode })))}>{t("СОБРАТЬ ОТРЯД", "ASSEMBLE SQUAD")} <span>»</span></button>
        <h2>{t("Режим игры", "Game mode")}</h2>
        <div className="modes game-modes">
          <button className="campaign-mode selected" aria-pressed={true}>Сюжетная кампания · кооператив</button>
          {coopModes.map(item => {
            const current = lobby?.coopMode ?? settings.coopMode;
            const locked = !!lobby && !lobby.owner;
            return <button key={item.key} className={"coop-mode" + (current === item.key ? " selected" : "")} aria-pressed={current === item.key}
              title={item.hint} disabled={(locked && current !== item.key) || !!operation}
              onClick={() => { if (locked || current === item.key) return; void act("Меняем режим", async () => {
                setSettings({ ...settings, coopMode: item.key });
                const room = await api.coopMode(item.key);
                if (room) setLobby(room);
              }); }}><span>{item.label}</span><i /></button>;
          })}
          <p className="fine mode-hint">{coopModes.find(item => item.key === (lobby?.coopMode ?? settings.coopMode))?.hint}
            {lobby && !lobby.owner ? " Режим выбирает хост." : ""}</p>
        </div>
        <h2>{t("Настройки сессии", "Session settings")}</h2>
        <div className="modes">{modes.map(item => <button key={item.key} aria-pressed={mode === item.key}
          className={mode === item.key ? "selected" : ""} onClick={() => setMode(item.key)}><span>{item.label}</span><i /></button>)}</div>
        <form className="code" onSubmit={event => { event.preventDefault(); void join(code); }}>
          <input value={code} onChange={event => setCode(event.target.value)} aria-label="Код лобби" placeholder="Код лобби" />
          <button disabled={!code.trim() || !status?.profile || !!operation}>{t("Войти", "Join")}</button>
        </form>
        <h2>{t("Друзья", "Friends")} <small className="friend-count">{friendList.filter(f => f.status !== "offline").length} в сети</small></h2>
        <div className="friends">
          {friendList.length === 0 && <p className="friend-empty">{status?.profile ? "Список друзей Steam пуст или ещё загружается." : "Подключись к Steam, чтобы увидеть друзей."}</p>}
          {friendList.filter(friend => showOffline || friend.status !== "offline").map(friend => {
            const inLobby = lobby?.members?.some(member => member.id === friend.id);
            return <div key={friend.id} className={"friend " + friend.status}>
              <Avatar className="friend-avatar" url={friend.avatar} name={friend.name} /><span><b>{friend.name}</b><small>{inLobby ? "в твоём лобби" : friendStatus[friend.status]}</small></span>
              {friend.lobby && friend.lobby !== lobby?.id && !inLobby &&
                <button className="friend-join" disabled={!!operation} onClick={() => void join(friend.lobby!)}>Войти</button>}
              <button disabled={!lobby || inLobby || friend.status === "offline" || !!operation}
                title={!lobby ? "Сначала собери отряд" : undefined}
                onClick={() => void act("Приглашение", async () => { await api.invite(friend.id); setLobby(await api.lobby());
                  return `Приглашение отправлено: ${friend.name}`; })}>Позвать</button>
            </div>;
          })}
          {friendList.some(friend => friend.status === "offline") && <button className="friend-toggle" onClick={() => setShowOffline(!showOffline)}>
            {showOffline ? "Скрыть не в сети" : `Показать не в сети (${friendList.filter(f => f.status === "offline").length})`}</button>}
        </div>
      </aside>
      <section className="panels">
        <section className="journal">
          <div className="panel-title"><h2>{t("Лобби", "Lobbies")}</h2><button disabled={loading || !status?.profile} onClick={() => void refresh()}>↻ {t("Обновить", "Refresh")}</button></div>
          <div className="table-scroll"><table><thead><tr>{[t("Хост","Host"),t("Миссия","Mission"),t("Карта","Map"),t("Места","Seats"),t("Пинг","Ping"),t("Доступ","Access")].map(x => <th key={x}>{x}</th>)}</tr></thead>
            <tbody>{visible.map(item => <tr key={item.id}><td><button disabled={!!operation} onClick={() => void join(item.id)} title="Войти в лобби">{item.host}</button></td>
              <td>{item.mission.name}</td><td>{item.mission.map}</td><td>{item.count}/{item.capacity}</td><td>{item.ping === undefined ? "—" : item.ping + " мс"}</td>
              <td>{item.type === "public" ? "Открыто" : item.type === "friends" ? "Друзья" : "По коду"}</td></tr>)}</tbody></table>
            {!visible.length && <p className="empty">{loading ? "Обновляем список…" : status?.error || "Подходящих лобби пока нет."}</p>}
          </div>
          <div className="filters"><input aria-label="Поиск лобби" placeholder="Поиск хоста или миссии" value={search} onChange={e => setSearch(e.target.value)} />
            <select aria-label="Сложность" value={filterDifficulty} onChange={e => setFilterDifficulty(e.target.value)}>{difficulty.map(x => <option key={x}>{x}</option>)}</select>
            <select aria-label="Регион" value={filterRegion} onChange={e => setFilterRegion(e.target.value)}>{regions.map(x => <option key={x}>{x}</option>)}</select>
            <label><input type="checkbox" checked={friendsOnly} onChange={e => setFriendsOnly(e.target.checked)} /> Только друзья</label></div>
        </section>
        <section className="squad">
          <div className="panel-title"><h2>{t("Отряд", "Squad")}</h2><span>{lobby ? lobby.mission.name : t("Лобби не выбрано", "No lobby selected")}</span></div>
          <div className="slots">{Array.from({ length: 4 }, (_, index) => {
            const member = lobby?.members?.[index];
            return <div key={index} className={member?.ready ? "slot ready" : "slot"}><Avatar className="portrait" url={member?.avatar} name={member?.name} /><b>{member?.name ?? t("Свободно","Available")}</b>
              <small>{member ? member.ready ? "● Готов" : "○ Не готов" : "—"}</small></div>;
          })}</div>
          <div className="actions">
            <button disabled={!lobby || !!operation} onClick={() => void act("Сохраняем", async () => setLobby(await api.ready()))}>{player?.ready ? "Отменить готовность" : "Готов"}</button>
            <button disabled={!lobby || !status?.mock || !!operation} aria-pressed={muted} onClick={() => setMuted(!muted)}>{muted ? "Микрофон выкл." : "Микрофон вкл."}</button>
            <button disabled={!lobby || !!operation} onClick={() => void act("Приглашение", async () => { await api.invite(status?.mock ? status.friends.find(f => !lobby?.members?.some(m => m.id === f.id))?.id : undefined); setLobby(await api.lobby()); })}>Пригласить через Steam</button>
            <button disabled={!lobby} onClick={() => void act("Копирование", async () => { await navigator.clipboard.writeText(lobby!.id); return "Код лобби скопирован."; })}>Копировать код</button>
            <button disabled={!lobby || !!operation} className="leave" onClick={() => void act("Выходим", async () => { await api.leave(); setLobby(null); })}>Покинуть</button>
          </div>
          <div className="launch-bar">
            <div aria-live="polite">
              {lobby && <strong>Готовы {readyCount} из {lobby.count}</strong>}
              <span>{launchMessage ?? launchHint}</span>
            </div>
            <button className="launch-game" disabled={!!launchMessage || !!operation}
              onClick={() => void act("Запускаем", () => api.play())}>{lobby?.launchedBy ? "Войти в игру хоста" : campaign ? "Запустить кампанию" : "Запустить игру"}</button>
          </div>
          {events.length > 0 && <ul className="lobby-events" aria-label="События лобби">{events.map((event, index) => <li key={index}>{event}</li>)}</ul>}
        </section>
      </section>
    </main>
    <footer><span><i className={status?.profile ? "on" : ""} /> {status?.mock ? "Демо · локальные данные" : status?.profile ? "Steam подключён" : "Steam недоступен"}</span>
      <button onClick={() => void act("Оверлей", () => api.overlay())}>Steam Overlay <kbd>Shift + Tab</kbd></button>
      <small>{version} · Неофициальный фанатский проект. Не связан с Alter Games и Daedalic Entertainment.</small>
      <button className="collect-logs" disabled={!!operation} title="Собрать логи игры, мода и лаунчера в один архив, чтобы отправить его"
        onClick={() => void act("Собираем логи", () => api.collectLogs())}>Собрать логи</button>
      {update ? <button className="check-updates install-update" disabled={!!operation} title={update.notes}
        onClick={() => void act("Скачиваем обновление", async () => {
          setDownload(undefined);
          try { return await api.installUpdate(); } catch (failure) { setDownload(undefined); throw failure; }
        })}>Обновить до {update.version}{update.size ? ` · ${bytes(update.size)}` : ""}</button>
        : <button className="check-updates" disabled={!!operation} onClick={() => void act("Проверяем обновления", async () => {
          const result = await api.updates(); const fresh = await api.state(); if (fresh.update) setUpdate(fresh.update); return result; })}>Проверить обновления</button>}</footer>
    {(message || operation) && <div className="toast" role="status">{operation ? download && operation === "Скачиваем обновление"
      ? <div className="download"><span>Скачиваем обновление {download.version}: {downloadText(download)}</span>
        <progress value={download.received} max={download.total || undefined} /></div>
      : <><div className="belt" />{operation}…</> : <>{message}<button aria-label="Закрыть уведомление" onClick={() => setMessage("")}>×</button></>}</div>}
    {status?.error && <div className="overlay"><div className="dialog"><h2>Запустите Steam</h2><p>{status.error}</p>
      <button onClick={() => void act("Подключаем Steam", async () => setStatus(await api.retry()))}>Повторить</button> <button onClick={() => void act("Открываем демо", async () => setStatus(await api.demo()))}>Деморежим</button> <button onClick={() => void act("Журнал", () => api.saveLog())}>Сохранить журнал</button> <button onClick={() => void act("Собираем логи", () => api.collectLogs())}>Собрать логи</button></div></div>}
    {incoming && !status?.error && <div className="overlay"><div className="dialog"><h2>Приглашение в отряд</h2><p>Код лобби {incoming}</p><button disabled={!!operation} onClick={() => void join(incoming)}>Принять</button> <button onClick={() => setIncoming("")}>Отклонить</button></div></div>}
    {modal && <div className="overlay"><div className="dialog"><div className="panel-title"><h2>{t("Настройки","Settings")}</h2><button onClick={() => void closeSettings()}>×</button></div>
      <fieldset className="look"><legend>{t("Внешний вид", "Appearance")}</legend>
        <div className="swatches" role="radiogroup" aria-label={t("Цвет оформления", "Colour theme")}>{themes.map(theme =>
          <button key={theme.key} role="radio" aria-checked={settings.theme === theme.key} className={settings.theme === theme.key ? "swatch picked" : "swatch"}
            onClick={() => setSettings({ ...settings, theme: theme.key })}><i style={{ background: theme.color }} />{en ? theme.en : theme.ru}</button>)}</div>
        <label>{t("Фон", "Background")} <select value={settings.background} onChange={e => setSettings({ ...settings, background: e.target.value as Settings["background"] })}>
          <option value="camp">{t("Лагерь партизан", "Partisan camp")}</option><option value="dark">{t("Тёмный, без картинки", "Dark, no picture")}</option>
          {backgroundImage && <option value="custom">{t("Своя картинка", "Own picture")}</option>}</select>
          <button className="pick-background" onClick={() => void act("Выбираем фон", async () => {
            const result = await api.pickBackground();
            if (result) { setBackgroundImage(await api.backgroundImage()); setSettings({ ...settings, background: "custom" }); }
            return result;
          })}>{t("Своя картинка…", "Own picture…")}</button></label>
        <label>{t("Затемнение фона", "Background dimming")} {settings.dim}% <input type="range" min="0" max="90" step="5" value={settings.dim}
          onChange={e => setSettings({ ...settings, dim: Number(e.target.value) })} /></label>
        <label className="check"><input type="checkbox" checked={settings.motion} onChange={e => setSettings({ ...settings, motion: e.target.checked })} /> {t("Фон двигается за мышью", "Background follows the mouse")}</label>
        <label>{t("Масштаб интерфейса","Interface scale")} <select value={settings.zoom} onChange={e => setSettings({...settings, zoom:Number(e.target.value)})}>{zooms.map(x => <option key={x} value={x}>{Math.round(x*100)}%</option>)}</select></label>
        <p className="fine">{t("Окно: □ развернуть, ⛶ или F11 на весь экран, Esc выйти. Двойной щелчок по заголовку тоже разворачивает.",
          "Window: □ maximize, ⛶ or F11 full screen, Esc to leave. Double-click the title bar to maximize.")}</p>
        <button className="reset-look" onClick={() => void act("Сбрасываем вид", async () => { setSettings({ ...defaultSettings, ...await api.resetLook() }); setBackgroundImage(""); })}>{t("Вернуть стандартный вид", "Restore default look")}</button>
      </fieldset>
      <label>{t("Язык интерфейса","Interface language")} <select value={settings.language} onChange={e => setSettings({...settings,language:e.target.value as Settings["language"]})}><option value="ru">Русский</option><option value="en">English</option></select></label>
      <label>{t("Регион","Region")} <select value={settings.region} onChange={e => setSettings({...settings,region:e.target.value})}>{regions.map(x => <option key={x}>{x}</option>)}</select></label>
      <label>{t("Громкость · настройка прототипа","Volume · prototype setting")} <input type="range" min="0" max="100" value={settings.volume} onChange={e => setSettings({...settings,volume:Number(e.target.value)})}/></label>
      <label>{t("Discord-сервер", "Discord server")} <input type="url" placeholder={settings.discordDefault ?? "https://discord.gg/…"} value={settings.discord}
        onChange={e => setSettings({...settings, discord: e.target.value})} /></label>
      <label>{t("Канал обновлений", "Update channel")} <input type="url" placeholder={settings.updateDefault || "https://…/latest.json"} value={settings.updateUrl}
        onChange={e => setSettings({...settings, updateUrl: e.target.value})} /></label>
      <p className="fine">Адрес файла latest.json с описанием новой версии. Пустое поле значит канал проекта на GitHub. Лаунчер проверяет его при запуске и сам ставит обновление вместе с папкой Coop.</p>
      {message && <p role="status">{message}</p>}
      <button onClick={() => void act("Сохраняем", async () => { setSettings(await api.settings(settings)); setModal(false); })}>Сохранить</button> <button onClick={() => void act("Собираем логи", () => api.collectLogs())}>Собрать логи</button> <button onClick={() => void act("Журнал", () => api.logs())}>Открыть папку логов</button> <button onClick={() => void act("Журнал", () => api.saveLog())}>Сохранить лог</button>
      <p className="fine">Неофициальный фанатский проект. Не связан с Alter Games и Daedalic Entertainment.</p></div></div>}
  </div>;
}
function clean(error: unknown) { return String(error instanceof Error ? error.message : error).replace(/^Error invoking remote method '[^']+': Error: /, ""); }
createRoot(document.getElementById("root")!).render(<App />);
