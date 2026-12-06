import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import steamworks from "steamworks.js";
import { nativeImage } from "electron";
import { gameId } from "./game.mjs";
import { missions, type CoopMode, type CreateRoom, type Friend, type LobbyService, type Room } from "./lobbies.mjs";
type SteamClient = ReturnType<typeof steamworks.init>;
type Lobby = Awaited<ReturnType<SteamClient["matchmaking"]["createLobby"]>>;

const marker = "partisans-fan-coop-v1";
const launchKey = "launch";
const require = createRequire(import.meta.url);

function bindSteamLobbyApi() {
  const { load } = require("koffi") as typeof import("koffi");
  const steamDir = dirname(require.resolve("steamworks.js"))
    .replace(/([\\/])app\.asar([\\/])/, "$1app.asar.unpacked$2");
  const library = load(join(steamDir, "dist", "win64", "steam_api64.dll"));
  const friends = library.func("void *SteamAPI_SteamFriends_v017()")();
  const matchmaking = library.func("void *SteamAPI_SteamMatchmaking_v009()")();
  if (!friends || !matchmaking) throw new Error("Steam Friends или Matchmaking API недоступен.");

  const getName = library.func("str SteamAPI_ISteamFriends_GetFriendPersonaName(void *, uint64_t)");
  const requestName = library.func("bool SteamAPI_ISteamFriends_RequestUserInformation(void *, uint64_t, bool)");
  const setMemberData = library.func("void SteamAPI_ISteamMatchmaking_SetLobbyMemberData(void *, uint64_t, str, str)");
  const getMemberData = library.func("str SteamAPI_ISteamMatchmaking_GetLobbyMemberData(void *, uint64_t, uint64_t, str)");
  const getSteamPath = library.func("str SteamAPI_GetSteamInstallPath()");
  const immediateFriends = 4; // k_EFriendFlagImmediate
  const friendCount = library.func("int SteamAPI_ISteamFriends_GetFriendCount(void *, int)");
  const friendByIndex = library.func("uint64_t SteamAPI_ISteamFriends_GetFriendByIndex(void *, int, int)");
  const personaState = library.func("int SteamAPI_ISteamFriends_GetFriendPersonaState(void *, uint64_t)");
  const { struct } = require("koffi") as typeof import("koffi");
  // Registers the struct type used by name in the GetFriendGamePlayed prototype below.
  struct("PartisansFriendGameInfo", { gameId: "uint64_t", ip: "uint32_t", gamePort: "uint16_t", queryPort: "uint16_t", lobby: "uint64_t" });
  const gamePlayed = library.func("bool SteamAPI_ISteamFriends_GetFriendGamePlayed(void *, uint64_t, _Out_ PartisansFriendGameInfo *)");
  const inviteToLobby = library.func("bool SteamAPI_ISteamMatchmaking_InviteUserToLobby(void *, uint64_t, uint64_t)");
  const readyKey = "partisans_ready";
  // Avatars: Steam keeps them as image handles; the RGBA pixels become a PNG data URL for the window.
  const utils = library.func("void *SteamAPI_SteamUtils_v010()")();
  const mediumAvatar = library.func("int SteamAPI_ISteamFriends_GetMediumFriendAvatar(void *, uint64_t)");
  const imageSize = library.func("bool SteamAPI_ISteamUtils_GetImageSize(void *, int, _Out_ uint32_t *, _Out_ uint32_t *)");
  const imageRgba = library.func("bool SteamAPI_ISteamUtils_GetImageRGBA(void *, int, _Out_ uint8_t *, int)");
  const avatars = new Map<string, { handle: number; url?: string }>();
  const avatar = (steamId: bigint): string | undefined => {
    if (!utils) return undefined;
    const key = steamId.toString();
    try {
      const handle = Number(mediumAvatar(friends, steamId));
      if (handle <= 0) { // 0: none yet, -1: loading; asking for the user's information also fetches the avatar
        if (handle === 0) requestName(friends, steamId, false);
        return avatars.get(key)?.url;
      }
      const cached = avatars.get(key);
      if (cached?.handle === handle) return cached.url;
      const width = [0], height = [0];
      if (!imageSize(utils, handle, width, height) || !width[0] || width[0] > 256 || height[0] > 256) return cached?.url;
      const pixels = Buffer.alloc(width[0] * height[0] * 4);
      if (!imageRgba(utils, handle, pixels, pixels.length)) return cached?.url;
      for (let index = 0; index < pixels.length; index += 4) { // RGBA -> BGRA for nativeImage
        const red = pixels[index]; pixels[index] = pixels[index + 2]; pixels[index + 2] = red;
      }
      const url = nativeImage.createFromBitmap(pixels, { width: width[0], height: height[0] }).toDataURL();
      avatars.set(key, { handle, url });
      return url;
    } catch { return avatars.get(key)?.url; }
  };
  return {
    avatar,
    steamDirectory(): string | undefined { return getSteamPath() ?? undefined; },
    getName(steamId: bigint): string | undefined {
      const name: string | null = getName(friends, steamId);
      if (name && name !== "[unknown]") return name;
      requestName(friends, steamId, true);
      return undefined;
    },
    isReady(lobbyId: bigint, steamId: bigint): boolean {
      return getMemberData(matchmaking, lobbyId, steamId, readyKey) === "1";
    },
    setReady(lobbyId: bigint, ready: boolean) {
      setMemberData(matchmaking, lobbyId, readyKey, ready ? "1" : "0");
    },
    friends(): Friend[] {
      const list: Friend[] = [];
      const count = Math.min(Number(friendCount(friends, immediateFriends)) || 0, 250);
      for (let index = 0; index < count; index++) {
        const id = BigInt(friendByIndex(friends, index, immediateFriends));
        if (id === 0n) continue;
        const state = Number(personaState(friends, id));
        let status: Friend["status"] = state === 0 ? "offline" : state === 1 || state === 5 || state === 6 ? "online" : "away";
        let lobby: string | undefined;
        if (state !== 0) {
          try {
            const info: { gameId?: bigint | number; lobby?: bigint | number } = {};
            if (gamePlayed(friends, id, info) && BigInt(info.gameId ?? 0) % (1n << 24n) === BigInt(gameId)) {
              status = "game";
              // Steam reports the lobby a friend is in when it is joinable (friends-only or public).
              if (info.lobby && BigInt(info.lobby) !== 0n) lobby = BigInt(info.lobby).toString();
            }
          } catch { /* Game info is optional. */ }
        }
        list.push({ id: id.toString(), name: getName(friends, id) || "Друг Steam", status, lobby, avatar: avatar(id) });
      }
      const order = { game: 0, online: 1, away: 2, offline: 3 };
      return list.sort((a, b) => order[a.status] - order[b.status] || a.name.localeCompare(b.name, "ru"));
    },
    invite(lobbyId: bigint, friendId: bigint) { return Boolean(inviteToLobby(matchmaking, lobbyId, friendId)); },
  };
}

export class SteamLobbyService implements LobbyService {
  private readonly client: SteamClient;
  private readonly callbacks;
  private readonly lobbyApi?: ReturnType<typeof bindSteamLobbyApi>;
  private room: Lobby | null = null;
  constructor(onInvite: (id: string) => void, log: (message: string) => void, onRoomChange?: () => void) {
    const developmentId = process.env.PARTISANS_TEST_APP_ID;
    if (developmentId && !/^\d{1,10}$/.test(developmentId)) throw new Error("Некорректный тестовый App ID.");
    this.client = steamworks.init(developmentId ? Number(developmentId) : undefined);
    try { this.lobbyApi = bindSteamLobbyApi(); }
    catch (failure) { log(String(failure)); }
    this.callbacks = [
      this.client.callback.register(steamworks.SteamCallback.GameLobbyJoinRequested,
        event => onInvite(event.lobby_steam_id.toString())),
      this.client.callback.register(steamworks.SteamCallback.LobbyDataUpdate,
        event => { if (event.success && event.lobby === this.room?.id) onRoomChange?.(); }),
      this.client.callback.register(steamworks.SteamCallback.LobbyChatUpdate,
        event => { if (event.lobby === this.room?.id) onRoomChange?.(); }),
    ];
    this.presence("В лаунчере");
  }
  private presence(status: string) {
    this.client.localplayer.setRichPresence("status", status);
  }
  profile() {
    const steamId = this.client.localplayer.getSteamId().steamId64;
    return { id: steamId.toString(), name: this.client.localplayer.getName(),
      level: this.client.localplayer.getLevel(), ownsGame: this.client.apps.isSubscribedApp(gameId), avatar: this.lobbyApi?.avatar(steamId) };
  }
  gameLaunchPaths() {
    if (!this.client.apps.isSubscribedApp(gameId)) throw new Error("На активном аккаунте Steam не найдена лицензия Partisans 1941.");
    if (!this.client.apps.isAppInstalled(gameId)) throw new Error("Partisans 1941 не установлена в Steam.");
    const steamDir = this.lobbyApi?.steamDirectory();
    if (!steamDir) throw new Error("Steam не вернул путь к клиенту. Перезапусти Steam и лаунчер.");
    return { installDir: this.client.apps.appInstallDir(gameId), steamDir };
  }
  private describe(lobby: Lobby): Room {
    // Read keys one by one: getFullData() came back empty for joined lobbies in a 1.0.6 test, so the mission fell back to the first one.
    const key = (name: string) => lobby.getData(name) ?? undefined;
    const data = { mission: key("mission"), mode: key("mode"), region: key("region"), host: key("host"), hostId: key("hostId"), coopMode: key("coopMode") };
    const self = this.profile();
    const ownerId = lobby.getOwner().steamId64;
    const owner = ownerId.toString();
    const inLobby = this.room?.id === lobby.id;
    const ownerName = owner === self.id ? self.name : inLobby && ownerId > 0n ? this.lobbyApi?.getName(ownerId) : undefined;
    const advertisedHost = !data.hostId || data.hostId === owner || !inLobby ? data.host : undefined;
    const host = ownerName || advertisedHost || "Хост Steam";
    return {
      id: lobby.id.toString(), host, mission: missions.find(m => m.id === data.mission) ?? missions[0],
      region: data.region || "Любой", count: Number(lobby.getMemberCount()), capacity: Number(lobby.getMemberLimit() ?? 4n),
      type: data.mode === "friends" || data.mode === "invite" ? data.mode : "public",
      owner: owner === self.id,
      coopMode: data.coopMode === "join" ? "join" : "mirror",
      launchedBy: inLobby ? this.launchAnnouncedBy() : undefined,
      members: lobby.getMembers().map(player => {
        const id = player.steamId64.toString();
        const name = id === self.id ? self.name : id === owner ? host
          : (inLobby ? this.lobbyApi?.getName(player.steamId64) : undefined) ?? "Участник Steam";
        const ready = inLobby && (this.lobbyApi?.isReady(lobby.id, player.steamId64) ?? false);
        return { id, name, ready, avatar: this.lobbyApi?.avatar(player.steamId64) };
      }),
    };
  }
  async list() {
    if (!this.room) this.presence("Ищет отряд");
    const all = await this.client.matchmaking.getLobbies();
    return all.filter(lobby => lobby.getData("project") === marker).map(lobby => this.describe(lobby));
  }
  async create(input: CreateRoom) {
    const kind = input.type === "friends" ? this.client.matchmaking.LobbyType.FriendsOnly
      : input.type === "public" ? this.client.matchmaking.LobbyType.Public : this.client.matchmaking.LobbyType.Private;
    const lobby = await this.client.matchmaking.createLobby(kind, 4);
    const self = this.profile();
    if (!lobby.mergeFullData({ project: marker, mission: input.mission.id, mode: input.type, region: input.region, host: self.name, hostId: self.id,
      coopMode: input.coopMode === "join" ? "join" : "mirror" })) {
      lobby.leave();
      throw new Error("Steam не принял настройки лобби.");
    }
    this.leave();
    this.room = lobby;
    this.lobbyApi?.setReady(lobby.id, false);
    this.presence("В лобби: " + input.mission.name);
    return this.describe(lobby);
  }
  async join(id: string) {
    if (this.room?.id.toString() === id) return this.describe(this.room);
    const lobby = await this.client.matchmaking.joinLobby(BigInt(id));
    if (lobby.getData("project") !== marker) {
      lobby.leave();
      throw new Error("Это лобби не принадлежит фан-проекту.");
    }
    this.leave();
    this.room = lobby;
    this.lobbyApi?.setReady(lobby.id, false);
    const room = this.describe(lobby);
    this.presence("В лобби: " + room.mission.name);
    return room;
  }
  current() { return this.room ? this.describe(this.room) : null; }
  /** Host: tells every launcher in the lobby that the campaign is starting. Value: "<host SteamID64>:<time>". */
  announceLaunch() {
    if (!this.room) throw new Error("Сначала собери отряд.");
    const self = this.client.localplayer.getSteamId().steamId64.toString();
    if (!this.room.setData(launchKey, `${self}:${Date.now()}`)) throw new Error("Steam не принял сигнал запуска.");
  }
  /**
   * Member: the SteamID64 of the player who announced the launch, if it is someone else.
   * The announcer is stored in the signal itself, because lobby ownership moves to us once the host leaves.
   */
  launchAnnouncedBy(): string | undefined {
    if (!this.room) return undefined;
    const value = this.room.getData(launchKey);
    const host = value?.match(/^(\d{17}):\d+$/)?.[1];
    return host && host !== this.client.localplayer.getSteamId().steamId64.toString() ? host : undefined;
  }
  ready() {
    if (!this.room) return null;
    if (!this.lobbyApi) throw new Error("Steam не смог подключить статусы готовности. Открой журнал лаунчера.");
    const self = this.client.localplayer.getSteamId().steamId64;
    this.lobbyApi.setReady(this.room.id, !this.lobbyApi.isReady(this.room.id, self));
    return this.current();
  }
  leave() { this.room?.leave(); this.room = null; this.presence("В лаунчере"); }
  setCoopMode(mode: CoopMode) {
    if (!this.room) return null;
    if (this.room.getOwner().steamId64 !== this.client.localplayer.getSteamId().steamId64) throw new Error("Режим выбирает хост лобби.");
    if (!this.room.setData("coopMode", mode === "join" ? "join" : "mirror")) throw new Error("Steam не принял режим кооператива.");
    return this.current();
  }
  friends() {
    try { return this.lobbyApi?.friends() ?? []; }
    catch { return []; }
  }
  /** With a friend's SteamID64: send that friend a Steam invite. Without: open Steam's invite dialog. */
  invite(id?: string) {
    if (!this.room) throw new Error("Сначала собери отряд.");
    if (id && /^\d{17}$/.test(id) && this.lobbyApi) {
      if (!this.lobbyApi.invite(this.room.id, BigInt(id))) throw new Error("Steam не отправил приглашение.");
      return;
    }
    this.room.openInviteDialog();
  }
  overlay() { this.client.overlay.activateDialog(this.client.overlay.Dialog.Friends); }
  close() {
    for (const callback of this.callbacks) callback.disconnect();
    this.leave();
    this.client.localplayer.setRichPresence("status", null);
  }
}
