export const missions = [
  { id: "convoy", name: "Засада на конвой", map: "Брянские леса", difficulty: "Средняя", mark: "◆" },
  { id: "bridge", name: "Диверсия на мосту", map: "Деревня Ключи", difficulty: "Высокая", mark: "╳" },
  { id: "night", name: "Ночной рейд", map: "Брянские леса", difficulty: "Средняя", mark: "◐" },
  { id: "camp", name: "Оборона лагеря", map: "Деревня Ключи", difficulty: "Низкая", mark: "▣" },
  { id: "campaign", name: "Сюжетная кампания", map: "Кампания Partisans 1941", difficulty: "По настройкам игры", mark: "★" },
] as const;
export type Mission = typeof missions[number];
export type LobbyType = "friends" | "public" | "invite";
export type Profile = { id: string; name: string; level?: number; owned?: boolean; avatar?: string };
/** A Steam friend for the lobby's friends list. status: "game" = in Partisans 1941, "online", "away", "offline". */
export type Friend = { id: string; name: string; status: "game" | "online" | "away" | "offline"; lobby?: string; avatar?: string };
export type Member = { id: string; name: string; ready: boolean; avatar?: string };
/** mirror: each player runs their own game of the same mission; join: player 2 enters the host's game. */
export type CoopMode = "mirror" | "join";
export type Room = { id: string; host: string; mission: Mission; region: string; count: number; capacity: number; type: LobbyType; ping?: number; members?: Member[]; owner?: boolean;
  coopMode?: CoopMode;
  /** SteamID64 of the host who already started the co-op campaign; set only for the other players. */
  launchedBy?: string };
export type CreateRoom = { mission: Mission; type: LobbyType; region: string; coopMode?: CoopMode };

export function launchBlocker(room: Room | null): string | undefined {
  if (!room) return "Создай лобби или войди по коду.";
  if (room.launchedBy) return undefined;
  if (!room.owner) return "Игру запускает хост. Когда он запустит кампанию, здесь появится кнопка входа.";
  if ((room.members?.filter(member => member.ready).length ?? 0) < 2) return "Для запуска два игрока должны нажать «Готов».";
  if ((room.members?.length ?? 0) > 2) return "Кооп-мод пока поддерживает двух игроков. Оставь в лобби одного друга.";
  return undefined;
}

/** The other player of a two-player campaign lobby, or undefined when the lobby cannot use the co-op mod. */
export function coopPeer(room: Room | null, selfId: string | undefined): string | undefined {
  // Every lobby is a co-op campaign now; the old "single mission" lobbies were placeholders.
  if (!room || !selfId || room.members?.length !== 2) return undefined;
  const peer = room.members.find(member => member.id !== selfId);
  return peer && /^\d{17}$/.test(peer.id) ? peer.id : undefined;
}

export interface LobbyService {
  profile(): Profile;
  list(): Promise<Room[]>;
  create(input: CreateRoom): Promise<Room>;
  join(id: string): Promise<Room>;
  current(): Room | null;
  ready(): Room | null;
  leave(): void;
  friends(): Friend[];
  invite(id: string): void;
  overlay(): void;
  /** Host: the co-op mode both players launch with. */
  setCoopMode(mode: CoopMode): Room | null;
}

export class MockLobbyService implements LobbyService {
  private room: Room | null = null;
  private readonly rooms: Room[] = [
    { id: "1", host: "Рябой", mission: missions[0], region: "Европа", count: 2, capacity: 4, type: "public", ping: 38 },
    { id: "2", host: "Кедр", mission: missions[1], region: "Европа", count: 3, capacity: 4, type: "friends", ping: 54 },
    { id: "3", host: "Волга", mission: missions[2], region: "Азия", count: 2, capacity: 4, type: "public", ping: 91 },
    { id: "4", host: "Заря", mission: missions[3], region: "Европа", count: 3, capacity: 4, type: "public", ping: 47 },
  ];
  profile() { return { id: "demo", name: "Лесник", level: 27 }; }
  setCoopMode(mode: CoopMode) {
    if (this.room?.owner) this.room = { ...this.room, coopMode: mode };
    return this.room;
  }
  async list() { return this.rooms; }
  async create(input: CreateRoom) {
    this.room = { ...input, id: "1941", host: "Лесник", count: 1, capacity: 4, owner: true,
      members: [{ id: "demo", name: "Лесник", ready: false }] };
    return this.room;
  }
  async join(id: string) {
    const found = this.rooms.find(room => room.id === id);
    if (!found) throw new Error("Лобби с таким кодом не найдено.");
    this.room = { ...found, owner: false, count: found.count + 1,
      members: [{ id: found.id, name: found.host, ready: true }, { id: "demo", name: "Лесник", ready: false }] };
    return this.room;
  }
  current() { return this.room; }
  ready() {
    const self = this.room?.members?.find(member => member.id === "demo");
    if (self) self.ready = !self.ready;
    return this.room;
  }
  leave() { this.room = null; }
  friends(): Friend[] { return [{ id: "f1", name: "Сапёр", status: "game", lobby: "2" }, { id: "f2", name: "Ворон", status: "offline" }]; }
  invite(id: string) {
    const friend = this.friends().find(f => f.id === id);
    const members = this.room?.members;
    if (friend && this.room && members && members.length < 4 && !members.some(m => m.id === id)) {
      members.push({ ...friend, ready: true });
      this.room.count = members.length;
    }
  }
  overlay() { throw new Error("Оверлей Steam доступен после запуска через Steam."); }
}
