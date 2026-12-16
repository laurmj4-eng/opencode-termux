import assert from 'node:assert/strict';
import { compileLimitPatterns } from './limit-patterns.mjs';

const patterns = compileLimitPatterns(['429', 'rate.?limit', 'Free usage limit reached']);
const isLimit = (text) => patterns.some((pattern) => pattern.test(text));

assert.equal(isLimit('wrote 142935 bytes'), false, 'number substring must not match 429');
assert.equal(isLimit('127.0.0.1:42999'), false, 'port substring must not match 429');
assert.equal(isLimit('HTTP 429 Too Many Requests'), true, 'standalone 429 must match');
assert.equal(isLimit('status:429'), true, 'delimited 429 must match');
assert.equal(isLimit('provider rate limit reached'), true, 'regex patterns must still match');
assert.equal(isLimit('Free usage limit reached'), true, 'literal limit text must still match');
assert.equal(isLimit('the word capacity is not in this config'), false, 'unrelated text must not match');

console.log('PASS autoloop limit pattern normalization');
