"use strict";

var assert = require("assert");
var fs = require("fs");
var os = require("os");
var path = require("path");
var Store = require("../service/profile-store").Store;

var temp = fs.mkdtempSync(path.join(os.tmpdir(), "wns-store-"));
var store = new Store(temp);
var smb = {
  id: "games",
  displayName: "Meine Spiele",
  protocol: "smb",
  server: "192.0.2.10",
  remotePath: "Games",
  mountName: "games",
  readOnly: true,
  autoConnect: true,
  cacheMode: "balanced",
  apps: ["org.scummvm.scummvm"],
  username: "games",
  password: "secret",
  domain: "WORKGROUP"
};

store.save(smb, "obscured-value");
var profiles = store.list();
assert.strictEqual(profiles.length, 1);
assert.strictEqual(profiles[0].displayName, "Meine Spiele");
assert.strictEqual(profiles[0].cacheMode, "balanced");
assert.strictEqual(profiles[0].hasCredentials, true);
assert.strictEqual(Object.prototype.hasOwnProperty.call(profiles[0], "password"), false);
assert.strictEqual(fs.statSync(path.join(temp, "profiles/games.conf")).mode & 511, 384);
assert.strictEqual(fs.statSync(path.join(temp, "credentials/games.conf")).mode & 511, 384);

smb.password = "";
smb.displayName = "Spiele aktualisiert";
store.save(smb);
assert.strictEqual(store.list()[0].displayName, "Spiele aktualisiert");
assert.ok(fs.readFileSync(path.join(temp, "credentials/games.conf"), "utf8").indexOf("obscured-value") !== -1);

var second = Object.assign({}, smb, { id: "games-2", displayName: "Zweite Freigabe", password: "other-secret" });
assert.throws(function () { store.save(second, "other-obscured"); }, /Mountname/);
second.mountName = "games-2";
store.save(second, "other-obscured");
assert.strictEqual(store.list().length, 2);

assert.throws(function () { store.validatePayload(Object.assign({}, smb, { cacheMode: "unlimited" })); }, /Cache-Modus/);
assert.throws(function () { store.validatePayload(Object.assign({}, smb, { protocol: "nfs", remotePath: "/Games", cacheMode: "balanced" })); }, /nur für SMB/);
assert.throws(function () { store.validatePayload(Object.assign({}, smb, { remotePath: "../etc" })); }, /ungültig/);
assert.throws(function () { store.validatePayload(Object.assign({}, smb, { server: "nas;reboot" })); }, /ungültig/);
assert.throws(function () { store.validatePayload(Object.assign({}, smb, { apps: ["org.scummvm.scummvm;reboot"] })); }, /ungültig/);

store.remove("games");
store.remove("games-2");
assert.strictEqual(store.list().length, 0);
var incomplete = Object.assign({}, smb, { id: "incomplete", password: "" });
assert.throws(function () { store.save(incomplete); }, /Passwort fehlt/);
assert.strictEqual(fs.existsSync(path.join(temp, "profiles/incomplete.conf")), false);
var nfs = Object.assign({}, smb, { id: "nfs3", protocol: "nfs", remotePath: "/export/games", mountName: "games-v3", cacheMode: "off", nfsVersion: "3" });
store.save(nfs);
assert.strictEqual(store.list()[0].nfsVersion, "3");
assert.strictEqual(store.list()[0].remotePath, "/export/games");
assert.strictEqual(store.validatePayload(Object.assign({}, nfs, { nfsVersion: undefined })).nfsVersion, "4");
assert.throws(function () { store.validatePayload(Object.assign({}, nfs, { nfsVersion: "2" })); }, /NFS-Version/);
store.remove("nfs3");
fs.rmSync(temp, { recursive: true, force: true });
console.log("All profile store tests passed.");
