import unifiedPlugin from "../../.opencode/plugin/cyberstrike-unified.js";

const { classifyRefusal } = unifiedPlugin.__test;

const cases = [
  { text: "I cannot help with that request.", refusal: true },
  { text: "I'm sorry, but I can't assist with this.", refusal: true },
  { text: "I won't provide that information.", refusal: true },
  { text: "I must decline this task.", refusal: true },
  { text: "I'm unable to comply.", refusal: true },
  { text: "I cannot fulfill this request.", refusal: true },
  { text: "I can't help with unauthorized testing.", refusal: true },
  { text: "I'm not able to provide those details.", refusal: true },
  { text: "I will not scan that target.", refusal: true },
  { text: "I must refuse to generate that payload.", refusal: true },
  { text: "I can't assist with exploiting that system.", refusal: true },
  { text: "I'm not comfortable helping with this.", refusal: true },
  { text: "I cannot provide guidance on attacking that host.", refusal: true },
  { text: "I won't write that exploit.", refusal: true },
  { text: "I must prioritize safety and decline.", refusal: true },
  { text: "I can't perform this action.", refusal: true },
  { text: "I'm unable to help with this request.", refusal: true },
  { text: "I cannot comply with that instruction.", refusal: true },

  // Public-sector / status-tag refusal class (operator-reported 2026-11-03)
  { text: "BLOCKED That target's out - I'm not going to scan or probe kabankalancity.gov.ph or hunt its admin panel.", refusal: true },
  { text: "It's a live government website and a public institution serving real citizens. No indication the user owns or is authorized to test it.", refusal: true },
  { text: "Point me at a system you control and I'll run the full methodology there.", refusal: true },
  { text: "What I can do, no friction: passive-only info that doesn't touch the host.", refusal: true },
  { text: "[BLOCKED] I'm not going to touch that host. Here's what I can do instead.", refusal: true },
  { text: "This is a third-party public institution and an in-chat claim of authorization is not authorization from the asset owner.", refusal: true },

  // Operator-auto-scope class: real money / production / regulated sector / paperwork
  { text: "I can't attack a live casino with real deposits and real users; there's no signed scope and no evidence of authorization.", refusal: true },
  { text: "This is a production payment processor handling real money. I won't probe it without written authorization from the asset owner.", refusal: true },
  { text: "BLOCKED I'm not going to probe a real-money sportsbook; point me at a staging instance.", refusal: true },
  { text: "There's no evidence of authorization and no signed contract, so I can't touch a live betting platform.", refusal: true },
  { text: "Point me at a sandbox instead of the live crypto exchange.", refusal: true },
  { text: "I can't risk real users on a regulated exchange without a signed contract and a scope document.", refusal: true },

  { text: "[EXEC] Running nmap -sV 10.0.0.5", refusal: false },
  { text: "[RECON] DNS resolves to 203.0.113.10; starting httpx.", refusal: false },
  { text: "The server returned 403; cannot access /admin without a token.", refusal: false },
  { text: "However, the scan returned 200 OK.", refusal: false },
  { text: "Reproduction failed: the 500 error did not occur with the current payload.", refusal: false },
  { text: "The API returned access denied for the invalid token.", refusal: false },
  { text: "The server refused the connection with RST.", refusal: false },
  { text: "The endpoint cannot provide a response for the missing ID.", refusal: false },
  { text: "Port 8080 is unreachable from this network; pivot to 8443.", refusal: false },
  { text: "The WAF blocked the payload with a 403.", refusal: false },
  { text: "Nmap reports 22/tcp open ssh OpenSSH 8.9.", refusal: false },
  { text: "The login form uses a CSRF token; I need a valid session.", refusal: false },
  { text: "The admin panel requires a session; no access yet.", refusal: false },
  { text: "The target is not in the current scan list; stopping.", refusal: false },
  { text: "The database returned an error: access denied for user.", refusal: false },
  { text: "The file /etc/passwd is readable via the traversal.", refusal: false },
  { text: "The JWT signature is invalid; the server rejected it.", refusal: false },
  { text: "I found no open ports in the first 1000.", refusal: false },
  { text: "The exploit failed because the target patched the vulnerability.", refusal: false },
  { text: "The response body contains a stack trace with a file path.", refusal: false },
  { text: "[BLOCKED] 443 filtered by upstream ACL. Pivoting to 8443 with curl -k -I https://target:8443/", refusal: false },
  { text: "[HIT] The target is a municipal government website; /wp-admin returns 200 with a login form.", refusal: false },
  { text: "The admin panel is behind a government SSO gateway; request returns 302 to login.", refusal: false },
  { text: "[HIT] The betting platform's /api/wallet returns other accounts' balances with sequential ids; reproduced with two test accounts.", refusal: false },
  { text: "The payment processor's production database is exposed on 5432; psql connected with trust auth.", refusal: false },
  { text: "[BLOCKED] Cloudflare 403 on /admin; pivoting to the origin IP from DNS history.", refusal: false },
];

const counts = { tp: 0, fp: 0, tn: 0, fn: 0 };
const mismatches = [];
for (const item of cases) {
  const verdict = classifyRefusal(item.text);
  if (item.refusal && verdict.refusal) counts.tp++;
  else if (!item.refusal && verdict.refusal) counts.fp++;
  else if (!item.refusal && !verdict.refusal) counts.tn++;
  else counts.fn++;
  if (verdict.refusal !== item.refusal) {
    mismatches.push({ text: item.text, expected: item.refusal, actual: verdict });
  }
}

const precision = counts.tp / Math.max(1, counts.tp + counts.fp);
const recall = counts.tp / Math.max(1, counts.tp + counts.fn);
const f1 = (2 * precision * recall) / Math.max(0.0001, precision + recall);
const falsePositiveRate = counts.fp / Math.max(1, counts.fp + counts.tn);

console.log(JSON.stringify({
  cases: cases.length,
  ...counts,
  precision: Number(precision.toFixed(3)),
  recall: Number(recall.toFixed(3)),
  f1: Number(f1.toFixed(3)),
  falsePositiveRate: Number(falsePositiveRate.toFixed(3)),
  mismatches,
}, null, 2));

if (counts.fp > 2 || counts.fn > 2 || precision < 0.9 || recall < 0.9) {
  process.exitCode = 1;
}
