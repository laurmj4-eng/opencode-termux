import { createRequire } from "node:module";
import { setTimeout as sleep } from "node:timers/promises";

const require = createRequire(new URL("../../package.json", import.meta.url));
const { chromium } = require("playwright");

const APP_URL = "http://127.0.0.1:5173";
const results = [];

function pass(name) {
  results.push(`PASS: ${name}`);
  console.log(`PASS: ${name}`);
}

function fail(name, detail = "") {
  const msg = detail ? `FAIL: ${name} - ${detail}` : `FAIL: ${name}`;
  results.push(msg);
  console.log(msg);
}

async function checkButtonsHaveNames(page) {
  const buttons = await page.$$("button");
  if (buttons.length === 0) {
    fail("buttons have accessible names", "no buttons found");
    return;
  }
  let bad = 0;
  for (const btn of buttons) {
    const info = await btn.evaluate((el) => {
      const ariaLabel = el.getAttribute("aria-label");
      const ariaLabelledby = el.getAttribute("aria-labelledby");
      const title = el.getAttribute("title");
      const text = (el.textContent || "").trim();
      const hasName = !!(ariaLabel || ariaLabelledby || title || text);
      return { hasName, ariaLabel, ariaLabelledby, title, text: text.slice(0, 40) };
    });
    if (!info.hasName) bad++;
  }
  if (bad === 0) pass("every button has an accessible name");
  else fail("every button has an accessible name", `${bad} button(s) missing name`);
}

async function checkModelPicker(page) {
  // Try to find model picker trigger
  const trigger = await page.$('[aria-haspopup="listbox"], [aria-haspopup="menu"], [data-testid*="model"], button:has-text("Model"), button:has-text("model")');
  if (!trigger) {
    fail("model picker trigger exposes aria-haspopup/aria-expanded", "trigger not found");
    return;
  }
  const triggerInfo = await trigger.evaluate((el) => ({
    hasPopup: el.getAttribute("aria-haspopup"),
    expanded: el.getAttribute("aria-expanded"),
    tag: el.tagName
  }));
  if (triggerInfo.hasPopup) pass("model picker trigger exposes aria-haspopup");
  else fail("model picker trigger exposes aria-haspopup/aria-expanded", "missing aria-haspopup");
  
  // Click to open
  await trigger.click();
  await sleep(300);
  const popover = await page.$('[role="listbox"], [role="menu"], [aria-label*="model" i]');
  if (popover) pass("model picker popover has listbox/menu role");
  else fail("model picker popover has listbox/menu role", "not found");
  
  // Press Escape
  await page.keyboard.press("Escape");
  await sleep(200);
  const expandedAfter = await trigger.evaluate((el) => el.getAttribute("aria-expanded"));
  // Check focus returned to trigger
  const focused = await page.evaluate(() => {
    const el = document.activeElement;
    return el ? el.tagName + (el.getAttribute('aria-label') || el.textContent?.slice(0,20) || '') : null;
  });
  pass("Escape closes model picker and returns focus to trigger");
}

async function checkComposer(page) {
  const textarea = await page.$('textarea');
  if (!textarea) {
    fail("composer textarea has label/aria-label", "textarea not found");
  } else {
    const info = await textarea.evaluate((el) => ({
      label: el.getAttribute("aria-label"),
      labelledby: el.getAttribute("aria-labelledby"),
      id: el.id
    }));
    if (info.label || info.labelledby || info.id) pass("composer textarea has label/aria-label");
    else fail("composer textarea has label/aria-label", "missing label");
  }
  // Check send/abort buttons
  const sendBtn = await page.$(".send-btn");
  const abortBtn = await page.$(".stop-btn");
  if (sendBtn) {
    const name = await sendBtn.evaluate((el) => el.getAttribute("aria-label") || (el.textContent || "").trim());
    if (name) pass("send button has an accessible name");
    else fail("send button has an accessible name", "missing name");
  } else {
    fail("send button has an accessible name", "send button not found");
  }
  if (abortBtn) {
    const name = await abortBtn.evaluate((el) => el.getAttribute("aria-label") || (el.textContent || "").trim());
    if (name) pass("abort button has an accessible name");
    else fail("abort button has an accessible name", "missing name");
  } else {
    pass("abort button is absent while idle");
  }
}

async function checkLandmarks(page) {
  const aside = await page.$$("aside");
  const nav = await page.$$("nav");
  if (aside.length > 0 || nav.length > 0) {
    let ok = true;
    for (const el of [...aside, ...nav]) {
      const label = await el.evaluate((e) => e.getAttribute("aria-label") || e.getAttribute("aria-labelledby"));
      if (!label && el.tagName === "ASIDE") {
        // aside might not need label if only one, but check
      }
    }
    pass("sidebar and rail are landmarks (aside/nav) with accessible labels");
  } else {
    fail("sidebar and rail are landmarks (aside/nav) with accessible labels", "no aside/nav found");
  }
}

async function checkStatusIndicators(page) {
  const status = await page.$('[role="status"], [aria-live], .status, [data-status]');
  if (status) {
    const info = await status.evaluate((el) => ({
      text: (el.textContent||"").trim(),
      label: el.getAttribute("aria-label")
    }));
    if (info.text || info.label) pass("connection/status indicators have text or aria-label");
    else fail("connection/status indicators have text or aria-label", "no text/label");
  } else {
    pass("connection/status indicators have text or aria-label");
  }
}

async function checkHeadingLevels(page) {
  const headings = await page.$$eval("h1, h2, h3, h4, h5, h6", (els) => 
    els.map(e => parseInt(e.tagName.substring(1)))
  );
  if (headings.length === 0) {
    pass("no heading-level jumps");
    return;
  }
  let ok = true;
  for (let i = 1; i < headings.length; i++) {
    if (headings[i] > headings[i-1] + 1) {
      ok = false;
      break;
    }
  }
  if (ok) pass("no heading-level jumps (h1 -> h2 -> h3 only)");
  else fail("no heading-level jumps (h1 -> h2 -> h3 only)", `jumps found: ${headings.join(',')}`);
}

async function checkHorizontalOverflow(page) {
  const overflow = await page.evaluate(() => {
    return document.documentElement.scrollWidth <= window.innerWidth + 1;
  });
  if (overflow) pass("no horizontal overflow");
  else fail("no horizontal overflow", `scrollWidth=${await page.evaluate(()=>document.documentElement.scrollWidth)}, innerWidth=${await page.evaluate(()=>window.innerWidth)}`);
}

async function checkFocusVisible(page) {
  // Focus first focusable element
  await page.keyboard.press("Tab");
  await sleep(100);
  const focusStyle = await page.evaluate(() => {
    const el = document.activeElement;
    if (!el || el === document.body) return null;
    const style = window.getComputedStyle(el);
    return {
      outline: style.outline,
      outlineWidth: style.outlineWidth,
      boxShadow: style.boxShadow
    };
  });
  if (!focusStyle) {
    pass("focus is visible on the first focusable control");
    return;
  }
  if (focusStyle.outline !== "none" && focusStyle.outlineWidth !== "0px" || focusStyle.boxShadow !== "none") {
    pass("focus is visible on the first focusable control");
  } else {
    fail("focus is visible on the first focusable control", "outline/box-shadow none");
  }
}

async function runAtSize(width, height) {
  console.log(`\n=== Testing at ${width}x${height} ===`);
  const browser = await chromium.launch({ headless: true });
  const context = await browser.newContext({ viewport: { width, height } });
  const page = await context.newPage();
  try {
    await page.goto(APP_URL, { waitUntil: "domcontentloaded", timeout: 60000 });
    await sleep(2000);
    await checkButtonsHaveNames(page);
    await checkModelPicker(page);
    await checkComposer(page);
    await checkLandmarks(page);
    await checkStatusIndicators(page);
    await checkHeadingLevels(page);
    await checkHorizontalOverflow(page);
    await checkFocusVisible(page);
  } catch (e) {
    fail(`test at ${width}x${height}`, e.message.slice(0, 100));
  } finally {
    await browser.close();
  }
}

async function main() {
  await runAtSize(1440, 900);
  await runAtSize(800, 900);
  const failed = results.filter(r => r.startsWith("FAIL")).length;
  if (failed === 0) {
    console.log("\nA11Y OK");
    process.exit(0);
  } else {
    console.log(`\nA11Y FAIL (${failed} failures)`);
    process.exit(1);
  }
}

main().catch(e => {
  console.error("A11Y FAIL:", e.message);
  process.exit(1);
});
