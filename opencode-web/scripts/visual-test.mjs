import { createRequire } from "node:module";
import { setTimeout as sleep } from "node:timers/promises";

const require = createRequire(new URL("../../package.json", import.meta.url));
const { chromium } = require("playwright");
const { tmpdir } = require("node:os");
const { join } = require("node:path");

const APP_URL = "http://127.0.0.1:5173/";
const VIEWPORTS = [
  { width: 1440, height: 900 },
  { width: 1120, height: 800 },
  { width: 820, height: 900 },
  { width: 800, height: 900 },
  { width: 390, height: 844 },
];
const OUT_DIR = join(tmpdir(), "opencode");

const results = [];

function check(vp, name, ok, detail = "") {
  results.push({ vp, name, ok, detail });
  console.log(
    `${vp.width}x${vp.height}: ${ok ? "PASS" : "FAIL"}: ${name}${detail ? " - " + detail : ""}`
  );
}

async function boxOf(page, selector) {
  const loc = page.locator(selector);
  if ((await loc.count()) === 0) return null;
  return await loc.first().boundingBox();
}

async function isVis(page, selector) {
  const loc = page.locator(selector);
  if ((await loc.count()) === 0) return false;
  return await loc.first().isVisible();
}

async function checkOverflow(page, vp) {
  const ok = await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth + 1);
  if (!ok) {
    const [sw, iw] = await page.evaluate(() => [document.documentElement.scrollWidth, window.innerWidth]);
    check(vp, "no horizontal overflow", false, `scrollWidth=${sw} innerWidth=${iw}`);
  } else {
    check(vp, "no horizontal overflow", true);
  }
}

async function checkChatColumn(page, vp) {
  if (!(await isVis(page, ".chat-column"))) {
    check(vp, ".chat-column visible", false, "not visible");
    return;
  }
  const box = await boxOf(page, ".chat-column");
  const ok = Boolean(box) && box.width > 320;
  check(vp, ".chat-column width > 320", ok, ok ? "" : `width=${box ? box.width.toFixed(1) : "n/a"}`);
}

async function checkComposer(page, vp) {
  if (!(await isVis(page, ".composer"))) {
    check(vp, ".composer visible", false, "not visible");
    return;
  }
  const box = await boxOf(page, ".composer");
  const [vw, vh] = await page.evaluate(() => [window.innerWidth, window.innerHeight]);
  const ok =
    Boolean(box) &&
    box.x >= -1 &&
    box.y >= -1 &&
    box.x + box.width <= vw + 1 &&
    box.y + box.height <= vh + 1;
  check(vp, ".composer inside viewport", ok, ok ? "" : `box=${JSON.stringify(box)} viewport=${vw}x${vh}`);
}

async function checkTopbar(page, vp) {
  if (!(await isVis(page, ".top-bar"))) {
    check(vp, ".top-bar visible", false, "not visible");
    return;
  }
  const box = await boxOf(page, ".top-bar");
  const ok = Boolean(box) && box.height >= 40 && box.height <= 72;
  check(vp, ".top-bar height 40-72", ok, ok ? "" : `height=${box ? box.height.toFixed(1) : "n/a"}`);
}

async function checkSidebarRail(page, vp, width) {
  if (width <= 820) {
    const sVis = await isVis(page, ".sidebar");
    const rVis = await isVis(page, ".rail");
    check(vp, ".sidebar not visible (<=820)", !sVis, sVis ? "visible" : "");
    check(vp, ".rail not visible (<=820)", !rVis, rVis ? "visible" : "");
  } else if (width > 1120) {
    const sVis = await isVis(page, ".sidebar");
    const rVis = await isVis(page, ".rail");
    check(vp, ".sidebar visible (>1120)", sVis, sVis ? "" : "not visible");
    check(vp, ".rail visible (>1120)", rVis, rVis ? "" : "not visible");
  } else {
    check(vp, "sidebar/rail visibility", true, "skipped at 1120px boundary");
  }
}

async function checkModelPicker(page, vp) {
  if (!(await isVis(page, ".model-trigger"))) {
    check(vp, "model picker trigger visible", false, "not visible");
    return;
  }
  await page.locator(".model-trigger").click();
  const popover = page.locator(".model-pop");
  try {
    await popover.waitFor({ state: "visible", timeout: 5000 });
  } catch {
    check(vp, "model picker popover opens", false, "did not open");
    return;
  }
  await sleep(100);
  check(vp, "model picker popover opens", true);
  const box = await boxOf(page, ".model-pop");
  const vw = await page.evaluate(() => window.innerWidth);
  const ok = Boolean(box) && box.x >= -1 && box.x + box.width <= vw + 1;
  check(vp, "model picker popover inside viewport horizontally", ok, ok ? "" : `box=${JSON.stringify(box)} viewportWidth=${vw}`);
  await page.keyboard.press("Escape");
  await sleep(300);
  const closed = !(await isVis(page, ".model-pop"));
  check(vp, "model picker closes with Escape", closed, closed ? "" : "still open");
}

async function runAtSize(vp) {
  console.log(`\n=== Testing at ${vp.width}x${vp.height} ===`);
  const browser = await chromium.launch({ headless: true });
  const context = await browser.newContext({ viewport: { width: vp.width, height: vp.height } });
  const page = await context.newPage();
  try {
    await page.goto(APP_URL, { waitUntil: "load", timeout: 30000 });
    await sleep(1500);

    await checkOverflow(page, vp);
    await checkChatColumn(page, vp);
    await checkComposer(page, vp);
    await checkTopbar(page, vp);
    await checkSidebarRail(page, vp, vp.width);
    await checkModelPicker(page, vp);

    const shot = `${OUT_DIR}/visual-${vp.width}.png`;
    await page.screenshot({ path: shot });
    console.log(`${vp.width}x${vp.height}: screenshot ${shot}`);
  } catch (e) {
    check(vp, "unhandled error", false, e.message.slice(0, 120));
  } finally {
    await browser.close();
  }
  const vpResults = results.filter((r) => r.vp === vp);
  const failed = vpResults.some((r) => !r.ok);
  console.log(`${vp.width}x${vp.height}: ${failed ? "FAIL" : "PASS"}`);
  return !failed;
}

async function main() {
  let allOk = true;
  for (const vp of VIEWPORTS) {
    const ok = await runAtSize(vp);
    if (!ok) allOk = false;
  }
  if (allOk) {
    console.log("\nVISUAL OK");
    process.exit(0);
  } else {
    console.log("\nVISUAL FAIL");
    process.exit(1);
  }
}

main().catch((e) => {
  console.error("VISUAL FAIL:", e.message);
  process.exit(1);
});

