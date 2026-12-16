import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const guardFiles = [
  path.join(here, "index.js"),
  path.resolve(here, "..", "..", ".opencode", "plugin", "cyberstrike-unified.js"),
];

function loadGuard(file) {
  const source = fs.readFileSync(file, "utf8");
  const start = source.indexOf("const seenCommandsBySession");
  const add = source.indexOf("seen.add(sig);", start);
  assert.ok(start >= 0 && add >= 0, `guard block not found in ${file}`);
  const end = source.indexOf("\n}", add) + 2;
  const code = source.slice(start, end);
  const context = vm.createContext({});
  vm.runInContext(
    `${code}\nthis.__guard = { signature, guardCommand, seenCommandsBySession, sessionKey };`,
    context,
    { filename: file },
  );
  return context.__guard;
}

for (const file of guardFiles) {
  const label = path.basename(file);

  test(`${label}: whitespace-only differences collide`, () => {
    const { signature } = loadGuard(file);
    assert.equal(signature("nmap -sV 10.0.0.5"), signature("nmap   -sV   10.0.0.5 "));
  });

  test(`${label}: flag values are significant`, () => {
    const { signature } = loadGuard(file);
    assert.notEqual(
      signature("curl -X POST https://t/api"),
      signature("curl -X PUT https://t/api"),
    );
    assert.notEqual(
      signature("curl -d ROOT https://t/api"),
      signature("curl -d ADMIN https://t/api"),
    );
    assert.notEqual(signature("nmap -p 80 host"), signature("nmap -p 443 host"));
  });

  test(`${label}: flag order does not matter`, () => {
    const { signature } = loadGuard(file);
    assert.equal(signature("curl -s -k https://t"), signature("curl -k -s https://t"));
  });

  test(`${label}: exe and path shims fold to the binary`, () => {
    const { signature } = loadGuard(file);
    const base = signature("curl https://t/api");
    assert.equal(signature("curl.exe https://t/api"), base);
    assert.equal(signature("C:\\Tools\\curl.exe https://t/api"), base);
    assert.equal(signature("/usr/bin/curl https://t/api"), base);
  });

  test(`${label}: trailing separator does not mint a new signature`, () => {
    const { signature } = loadGuard(file);
    assert.equal(signature("nmap -sV host;"), signature("nmap -sV host"));
    assert.equal(signature("nmap -sV host &&"), signature("nmap -sV host"));
  });

  test(`${label}: pipeline filter changes are the same request`, () => {
    const { signature } = loadGuard(file);
    assert.equal(
      signature("curl https://t/api | grep A"),
      signature("curl https://t/api | grep B"),
    );
    assert.equal(signature("cat out.txt | grep A"), signature("cat out.txt | grep B"));
  });

  test(`${label}: chained commands keep their own identity`, () => {
    const { signature } = loadGuard(file);
    assert.notEqual(signature("cd x; nmap a"), signature("cd x; nmap b"));
    assert.notEqual(signature("a && b"), signature("a || b"));
  });

  test(`${label}: quoted separators stay inside the argument`, () => {
    const { signature } = loadGuard(file);
    assert.notEqual(signature("grep '|' one.txt"), signature("grep '|' two.txt"));
    assert.notEqual(signature("grep '|' one.txt"), signature("grep one.txt"));
  });

  test(`${label}: guard blocks same-session repeat only`, () => {
    const { guardCommand, seenCommandsBySession } = loadGuard(file);
    const run = (sessionID, command) =>
      guardCommand({ tool: "bash", sessionID }, { args: { command } });
    run("s1", "nmap -sV host");
    assert.throws(() => run("s1", "nmap  -sV host"), /SPAM-GUARD/);
    assert.doesNotThrow(() => run("s2", "nmap -sV host"));
    seenCommandsBySession.delete("s1");
    assert.doesNotThrow(() => run("s1", "nmap -sV host"));
  });

  test(`${label}: chat.message resets per-session state`, () => {
    const source = fs.readFileSync(file, "utf8");
    assert.match(source, /seenCommandsBySession\.delete\(sessionKey\(input\)\)/);
    assert.doesNotMatch(source, /seenCommands\.clear\(\)/);
  });

  test(`${label}: session.idle clears per-turn state`, () => {
    const source = fs.readFileSync(file, "utf8");
    assert.match(source, /seenCommandsBySession\.delete\(sessionID\)/);
  });
}

test("source and consolidated guard implementations are identical", () => {
  const extract = (file) => {
    const src = fs.readFileSync(file, "utf8");
    const start = src.indexOf("const seenCommandsBySession");
    const add = src.indexOf("seen.add(sig);", start);
    return src.slice(start, src.indexOf("\n}", add) + 2).replace(/\r\n/g, "\n").trim();
  };
  assert.equal(extract(guardFiles[0]), extract(guardFiles[1]));
});
