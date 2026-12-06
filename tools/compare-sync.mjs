#!/usr/bin/env node
// Compares the co-op mod's sync checks in the host's and player 2's UE4SS.log (mod 1.8.0 and newer) and finds the
// first moment the two games disagree: fighters, enemies, doors, quests, alert, mission. Prints the matching log
// lines of both sides around that moment and every order of player 2 with its stages on the host.
//
//   node tools/compare-sync.mjs <host UE4SS.log> <player 2 UE4SS.log> [--tolerance 600] [--all]
//
// The two PCs may be in different time zones: times are taken from the sync checks (Unix time), and each log's
// own clock in the line prefix is converted with the offset seen in its sync checks.
import { readFileSync } from "node:fs";

const MOD = "[PartisansSecondFighter] ";
const prefixTime = /^\[(\d{4})-(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)(?:\.\d+)?\]/;

export function parseLog(text) {
  const lines = text.split(/\r?\n/);
  const checks = new Map();
  const events = [];
  let offset = null; // Unix time minus the prefix clock read as UTC
  const clock = line => {
    const m = prefixTime.exec(line);
    return m ? Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6]) / 1000 : null;
  };
  lines.forEach((line, index) => {
    const at = line.indexOf(MOD);
    if (at < 0) return;
    const body = line.slice(at + MOD.length);
    let m;
    if ((m = /^Sync check (\d+) \(([^)]*)\) t=(\d+) (\S+) map=(\S+) world=(\S+) squad=(\S+) alert=(\d) speed=(\S+)/.exec(body))) {
      const t = +m[3];
      const local = clock(line);
      if (local !== null) offset = t - local;
      checks.set(+m[1], { n: +m[1], reason: m[2], t, role: m[4], map: m[5], world: m[6], squad: m[7], alert: m[8],
        speed: m[9], line: index + 1, fighters: new Map(), enemies: new Map(), objects: new Map(), clones: [] });
    } else if ((m = /^Sync (fighters|enemies|objects) (\d+): ?(.*)$/.exec(body))) {
      const check = checks.get(+m[2]);
      if (!check) return;
      for (const item of m[3].split("; ").filter(Boolean)) {
        const parts = item.split(" ");
        if (m[1] === "objects") check.objects.set(parts[0], parts.slice(1).join(" "));
        else {
          const [id, x, y, z, alive, hp] = parts;
          const target = m[1] === "fighters" ? check.fighters : check.enemies;
          if (target.has(id)) check.clones.push(id);
          target.set(id, { x: +x, y: +y, z: +z, alive: alive === "1", hp: hp === undefined ? -1 : +hp });
        }
      }
    } else {
      events.push({ line: index + 1, local: clock(line), text: body });
    }
  });
  // Unix time of every event, with the offset learnt from the sync checks.
  for (const event of events) event.t = event.local !== null && offset !== null ? event.local + offset : null;
  return { checks: [...checks.values()], events, offset };
}

function distance(a, b) { return Math.hypot(a.x - b.x, a.y - b.y); }

// Facts the two sides disagree on in one pair of checks. Each fact has a key, so that a difference seen in two
// pairs in a row (not just someone walking between the two moments) can be told apart.
export function differences(host, guest, tolerance) {
  const found = [];
  const add = (key, text) => found.push({ key, text });
  if (host.map !== guest.map) add("map", `миссия: у хоста ${host.map}, у гостя ${guest.map}`);
  if (host.squad !== guest.squad) add("squad", `отряд: у хоста ${host.squad}, у гостя ${guest.squad}`);
  if (host.alert !== guest.alert) add("alert", `тревога: у хоста ${host.alert === "1" ? "идёт" : "нет"}, у гостя ${guest.alert === "1" ? "идёт" : "нет"}`);
  for (const [side, check] of [["хоста", host], ["гостя", guest]])
    for (const id of new Set(check.clones)) add(`clone:${side}:${id}`, `в игре ${side} ${id} встречается дважды (клон)`);
  const compare = (kind, label, a, b) => {
    for (const [id, h] of a) {
      const g = b.get(id);
      if (!g) { add(`${kind}:${id}:missing`, `${label} ${id}: есть у хоста, нет у гостя`); continue; }
      if (h.alive !== g.alive) add(`${kind}:${id}:alive`, `${label} ${id}: у хоста ${h.alive ? "жив" : "мёртв"}, у гостя ${g.alive ? "жив" : "мёртв"}`);
      else if (h.alive && distance(h, g) > tolerance)
        add(`${kind}:${id}:place`, `${label} ${id}: разница позиций ${Math.round(distance(h, g))} (хост ${h.x},${h.y}, гость ${g.x},${g.y})`);
      if (h.alive && g.alive && h.hp >= 0 && g.hp >= 0 && Math.abs(h.hp - g.hp) > Math.max(10, h.hp * 0.1))
        add(`${kind}:${id}:hp`, `${label} ${id}: здоровье у хоста ${h.hp}, у гостя ${g.hp}`);
    }
    for (const id of b.keys()) if (!a.has(id)) add(`${kind}:${id}:extra`, `${label} ${id}: есть у гостя, нет у хоста`);
  };
  compare("fighter", "боец", host.fighters, guest.fighters);
  compare("enemy", "враг", host.enemies, guest.enemies);
  for (const [name, state] of host.objects) {
    const other = guest.objects.get(name);
    if (other !== undefined && other !== state) add(`object:${name}`, `объект ${name}: у хоста ${state}, у гостя ${other}`);
  }
  return found;
}

// Pairs of checks taken at (nearly) the same moment: each host check with the player 2 check closest in time.
export function pairChecks(host, guest, window = 10) {
  const pairs = [];
  for (const h of host.checks) {
    let best = null;
    for (const g of guest.checks) if (!best || Math.abs(g.t - h.t) < Math.abs(best.t - h.t)) best = g;
    if (best && Math.abs(best.t - h.t) <= window) pairs.push([h, best]);
  }
  return pairs;
}

// Player 2's orders as the host saw them: received, verdict, passed to the game, moving, result.
export function orderStages(events) {
  const orders = new Map();
  const touch = serial => orders.get(serial) ?? orders.set(serial, { serial, stages: [] }).get(serial);
  for (const event of events) {
    const m = /^Order (\d+)(?::| ) ?(.*)$/.exec(event.text);
    if (m) touch(+m[1]).stages.push({ t: event.t, text: m[2] });
  }
  return [...orders.values()].sort((a, b) => a.serial - b.serial);
}

function stamp(t) { return t === null ? "??:??:??" : new Date(t * 1000).toISOString().slice(11, 19) + " UTC"; }

export function report(hostText, guestText, { tolerance = 600, all = false } = {}) {
  const host = parseLog(hostText), guest = parseLog(guestText);
  const out = [];
  out.push(`Хост: ${host.checks.length} сверок, гость: ${guest.checks.length} сверок.`);
  if (!host.checks.length || !guest.checks.length) {
    out.push("Сверок нет хотя бы в одном журнале: нужен мод 1.8.0 у обоих и миссия дольше 20 секунд.");
    return out.join("\n");
  }
  const pairs = pairChecks(host, guest);
  out.push(`Пар сверок по времени: ${pairs.length}.`);
  // A difference counts once it is seen in two pairs in a row (a kill or a door reaches the other side within a
  // second, a walking fighter is a few metres apart for a moment); a different mission, squad or a clone at once.
  let runs = new Map(), first = null;
  const lasting = new Map();
  for (const [h, g] of pairs) {
    const found = differences(h, g, tolerance);
    const next = new Map();
    for (const item of found) {
      const run = runs.get(item.key) ?? { h, g, count: 0 };
      run.count += 1;
      next.set(item.key, run);
      const instant = ["map", "squad"].includes(item.key) || item.key.startsWith("clone");
      if ((instant || run.count >= 2) && !lasting.has(item.key)) {
        lasting.set(item.key, { since: run.h.t, text: item.text });
        if (!first || run.h.t < first.h.t) first = { h: run.h, g: run.g, item };
      }
    }
    if (all && found.length) out.push(`  ${stamp(h.t)} (хост #${h.n}, гость #${g.n}): ${found.map(item => item.text).join("; ")}`);
    runs = next;
  }
  if (!first) out.push(`Расхождений нет (допуск по позиции ${tolerance}).`);
  else {
    out.push("", `Первое расхождение: ${stamp(first.h.t)}, сверка хоста #${first.h.n} (строка ${first.h.line}), гостя #${first.g.n} (строка ${first.g.line}).`);
    out.push(`  ${first.item.text}`);
    const near = (log, label) => {
      const lines = log.events.filter(e => e.t !== null && e.t >= first.h.t - 25 && e.t <= first.h.t);
      out.push(`  Журнал ${label} за 25 с до этого (${lines.length} строк, последние 15):`);
      for (const e of lines.slice(-15)) out.push(`    ${stamp(e.t)} стр. ${e.line}: ${e.text.slice(0, 220)}`);
    };
    near(host, "хоста");
    near(guest, "гостя");
    out.push("", "Все устойчивые расхождения (с какого момента):");
    for (const { since, text } of lasting.values()) out.push(`  ${stamp(since)}: ${text}`);
  }
  const orders = orderStages(host.events);
  if (orders.length) {
    out.push("", "Приказы гостя на стороне хоста:");
    for (const order of orders) out.push(`  №${order.serial}: ${order.stages.map(s => `${stamp(s.t).slice(0, 8)} ${s.text}`).join(" → ")}`);
  }
  const given = guest.events.filter(e => /^Order #\d+ (given|handed|dropped)/.test(e.text));
  if (given.length) {
    out.push("", "Приказы на стороне гостя:");
    for (const e of given) out.push(`  ${stamp(e.t).slice(0, 8)} ${e.text}`);
  }
  return out.join("\n");
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const args = process.argv.slice(2);
  const files = args.filter(a => !a.startsWith("--") && !/^\d+$/.test(a));
  const toleranceAt = args.indexOf("--tolerance");
  if (files.length !== 2) {
    console.error("Usage: node tools/compare-sync.mjs <host UE4SS.log> <player 2 UE4SS.log> [--tolerance 600] [--all]");
    process.exit(2);
  }
  const read = file => readFileSync(file, "utf8");
  console.log(report(read(files[0]), read(files[1]), {
    tolerance: toleranceAt >= 0 ? +args[toleranceAt + 1] : 600, all: args.includes("--all") }));
}
