// Checks tools/compare-sync.mjs on two made-up logs: a host in Moscow, player 2 three hours ahead.
import assert from "node:assert/strict";
import { parseLog, report } from "./compare-sync.mjs";

const P = "[Lua] [PartisansSecondFighter] ";
const at = (clock, text) => `[2026-12-07 ${clock}.1234567] ${P}${text}`;
const check = (clock, n, t, role, alert, fighters, enemies, objects) => [
  at(clock, `Sync check ${n} (timer) t=${t} ${role} map=M1 world=100/1 squad=own alert=${alert} speed=1.00`),
  at(clock, `Sync fighters ${n}: ${fighters}`),
  at(clock, `Sync enemies ${n}: ${enemies}`),
  at(clock, `Sync objects ${n}: ${objects}`),
];
const t0 = Date.UTC(2026, 11, 7, 16, 0, 0) / 1000; // 19:00 in Moscow, 22:00 for player 2
const host = [
  at("18:59:50", "Order 1 received: M:1:2000:0:0 (assignment 1, current 1)"),
  at("18:59:50", "Order 1 accepted"),
  at("18:59:50", "Order 1: passed to the game: Fetisov goes to 2000,0"),
  at("18:59:51", "Order 1: Fetisov is moving"),
  at("18:59:55", "Order 1: Fetisov reached the point in 4.5 s"),
  ...check("19:00:00", 1, t0, "Host", 0, "h.Zorin 0 0 0 1 300; g.Zorin 100 0 0 1 300", "E_1 500 500 0 1; E_2 900 0 0 1", "Door_1 DoorState=1"),
  at("19:00:15", "Alert started in this game (Host)"),
  ...check("19:00:20", 2, t0 + 20, "Host", 1, "h.Zorin 0 0 0 1 255; g.Zorin 100 0 0 1 300", "E_1 500 500 0 1; E_2 900 0 0 0", "Door_1 DoorState=0"),
  ...check("19:00:40", 3, t0 + 40, "Host", 1, "h.Zorin 0 0 0 1 255; g.Zorin 100 0 0 1 300", "E_1 500 500 0 1; E_2 900 0 0 0", "Door_1 DoorState=0"),
].join("\n");
const guest = [
  at("21:59:50", "Order #1 given: M:1:2000:0:0"),
  at("21:59:50", "Order #1 handed to the bridge: M:1:2000:0:0 (handover 1)"),
  ...check("22:00:01", 1, t0 + 1, "Client", 0, "h.Zorin 0 0 0 1 300; g.Zorin 100 0 0 1 300", "E_1 510 500 0 1; E_2 900 0 0 1", "Door_1 DoorState=1"),
  at("22:00:18", "Killed the host's E_2 here (local E_2), telling the host"),
  ...check("22:00:21", 2, t0 + 21, "Client", 0, "h.Zorin 0 0 0 1 300; g.Zorin 100 0 0 1 300", "E_1 500 500 0 1; E_2 900 0 0 0", "Door_1 DoorState=1"),
  ...check("22:00:41", 3, t0 + 41, "Client", 0, "h.Zorin 0 0 0 1 300; g.Zorin 100 0 0 1 300; g.Zorin 120 0 0 1 300", "E_1 500 500 0 1; E_2 900 0 0 0", "Door_1 DoorState=1"),
].join("\n");

const parsed = parseLog(guest);
assert.equal(parsed.checks.length, 3);
assert.equal(parsed.offset, t0 + 1 - Date.UTC(2026, 11, 7, 22, 0, 1) / 1000, "time zone offset");
assert.equal(parsed.events.find(e => e.text.startsWith("Killed")).t, t0 + 18, "event time converted to Unix time");

const text = report(host, guest);
assert.match(text, /Пар сверок по времени: 3/);
assert.match(text, /Первое расхождение: 16:00:20 UTC/);
assert.match(text, /объект Door_1: у хоста DoorState=0, у гостя DoorState=1/);
assert.match(text, /тревога: у хоста идёт, у гостя нет/, "an alert that lasts two checks is reported");
assert.match(text, /здоровье у хоста 255, у гостя 300/);
assert.match(text, /g\.Zorin встречается дважды \(клон\)/);
assert.doesNotMatch(text, /E_1: разница позиций/, "10 units is within tolerance");
assert.match(text, /стр\. \d+: Killed the host's E_2 here/, "player 2's log lines before the divergence");
assert.match(text, /№1: \d\d:\d\d:\d\d received: M:1:2000:0:0 .* accepted → .* passed to the game: Fetisov goes to 2000,0 → .* Fetisov is moving → .* reached the point in 4\.5 s/);
assert.match(text, /Order #1 handed to the bridge/);
assert.match(report(host, ""), /Сверок нет/);
console.log("PASS compare-sync: pairs, time zones, first divergence, clones, orders");
