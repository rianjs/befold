// Usage: node scripts/benchmark-csv-parser.mjs /path/to/manifest.csv [baseline-ref]
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';

import { buildSync } from 'esbuild';

const app = resolve(import.meta.dirname, '..');
const file = process.argv[2];
assert.ok(file, 'Pass the CSV fixture path as the first argument.');
const baselineRef = process.argv[3] || 'HEAD';
const sourcePath = 'BefoldApp/viewer-src/csv-html.ts';
const baselineSource = execFileSync('git', ['show', `${baselineRef}:${sourcePath}`], {
  cwd: app,
  encoding: 'utf8',
});

function compile(source) {
  const output = buildSync({
    stdin: { contents: source, loader: 'ts', resolveDir: resolve(app, 'viewer-src') },
    bundle: true,
    platform: 'node',
    format: 'esm',
    write: false,
  }).outputFiles[0].text;
  return import('data:text/javascript;base64,' + Buffer.from(output).toString('base64'));
}

const baseline = await compile(baselineSource);
const current = await compile(readFileSync(resolve(app, 'viewer-src/csv-html.ts'), 'utf8'));
let comparisons = 0;
function compare(content, delimiter) {
  assert.deepEqual(
    current.tokenizeCsvRows(content, delimiter),
    baseline.tokenizeCsvRows(content, delimiter),
  );
  comparisons++;
}

// Exhaust every short combination, including malformed quotes and both newline forms.
const alphabet = ['a', ',', '"', '\r', '\n', '\t'];
function exhaust(prefix, remaining) {
  for (const delimiter of [',', '\t']) compare(prefix, delimiter);
  if (remaining > 0) {
    for (const character of alphabet) exhaust(prefix + character, remaining - 1);
  }
}
exhaust('', 6);

// Seeded longer inputs cover Unicode, escapes, delimiters and quotes in every position.
let seed = 42;
function random(max) {
  seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
  return seed % max;
}
const atoms = [...alphabet, '💛', 'e\u0301', '日', '\r\n', '\\n', '<script>'];
for (let sample = 0; sample < 10000; sample++) {
  let content = '';
  const length = random(200);
  for (let i = 0; i < length; i++) content += atoms[random(atoms.length)];
  compare(content, sample % 2 ? ',' : '\t');
}

const csv = readFileSync(file, 'utf8');
compare(csv, ',');
assert.deepEqual(current.buildCsvTable(csv, ','), baseline.buildCsvTable(csv, ','));
for (const numbers of [false, true]) {
  assert.equal(
    current.renderCsvSourceHtml(csv, ',', numbers),
    baseline.renderCsvSourceHtml(csv, ',', numbers),
  );
}

const measurements = [];
for (const method of ['tokenizeCsvRows', 'buildCsvTable', 'renderCsvSourceHtml']) {
  const timings = { baseline: [], current: [] };
  for (let run = 0; run < 5; run++) {
    // Alternate ordering so neither implementation always follows the other's allocations.
    const order = run % 2 ? ['current', 'baseline'] : ['baseline', 'current'];
    for (const version of order) {
      const start = performance.now();
      (version === 'baseline' ? baseline : current)[method](csv, ',', true);
      timings[version].push(Number((performance.now() - start).toFixed(2)));
    }
  }
  measurements.push({ method, milliseconds: timings });
}

console.log(
  JSON.stringify(
    {
      node: process.version,
      baselineRef,
      bytes: Buffer.byteLength(csv),
      parityInputs: comparisons,
      measurements,
    },
    null,
    2,
  ),
);
