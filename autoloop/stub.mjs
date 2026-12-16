// Stand-in for opencode used by the autoloop simulation harness.
// First run: prints the provider limit error, then keeps running so the
// supervisor has to deliver a real Ctrl+C into the PTY.
// Second run (after recovery): proves the restart happened, then exits cleanly.
import { existsSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const marker = join(process.cwd(), 'stub.limit-once');
const firstRun = !existsSync(marker);

console.log('stub opencode session started');
console.log('argv: ' + process.argv.slice(2).join(' '));
console.log('agent: web-lead | model: deepseek-v4.1-flash-free');
console.log('session: ses_e228cb759ffenHfCm33UFxGZ8Z (resumed)');

if (firstRun) {
  writeFileSync(marker, String(Date.now()));
  setTimeout(() => {
    console.error(
      'AI_APICallError: Free usage limit reached. Free models work in OpenCode (https://opencode.ai); subscribe to OpenCode Go to keep going: https://opencode.ai/go'
    );
  }, 1500);
} else {
  console.log('[stub] second run after recovery: no limit this time');
  setTimeout(() => {
    console.log('[stub] clean exit to end the test');
    process.exit(0);
  }, 4000);
}

let n = 0;
setInterval(() => {
  process.stdout.write(`[stub] tick ${++n}\n`);
}, 800);
