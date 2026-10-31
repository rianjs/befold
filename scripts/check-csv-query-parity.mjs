// ネイティブ文書 API と現行 viewer の意味値を照合する。時間計測や UI 操作は行わない。
// 先に benchmark-csv-query.swift をコンパイルし、BefoldApp で npm ci を実行する。
import assert from 'node:assert/strict';
import { Buffer } from 'node:buffer';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync, mkdirSync } from 'node:fs';
import { createRequire } from 'node:module';
import { join, resolve } from 'node:path';
import process from 'node:process';

const normalize = (text) => text.replace(/^\uFEFF/u, '').replaceAll(/\r\n|\r/gu, '\n');

const root = resolve(import.meta.dirname, '..');
const args = process.argv.slice(2);
const benchmark = resolve(
  args.shift() || join(root, '.tmp/csv-query-spike/benchmark-native-query'),
);
const require = createRequire(import.meta.url);
const { buildSync } = require(join(root, 'BefoldApp/node_modules/esbuild'));
mkdirSync(join(root, '.tmp'), { recursive: true });
const scratch = mkdtempSync(join(root, '.tmp/csv-query-parity-'));
try {
  const bundle = join(scratch, 'production-csv.cjs');
  buildSync({
    entryPoints: [join(root, 'BefoldApp/viewer-src/csv-html.ts')],
    bundle: true,
    platform: 'node',
    format: 'cjs',
    outfile: bundle,
  });
  globalThis.window = globalThis;
  const { parseCsv } = require(bundle);
  const cases = [
    ['', ','],
    ['\n', ','],
    ['\n\n', ','],
    [',', ','],
    ['""', ','],
    ['"",', ','],
    ['a,b\n1,2\n', ','],
    ['a,b\r1,2\r', ','],
    ['a,b,\n', ','],
    ['name,note\r\n"東京,大阪","one\r\ntwo ""quoted"""\r\n', ','],
    ['\uFEFFid,name\n1,日本語\n2,😀\n', ','],
    ['\uFEFF', ','],
    ['name,value\na,\uFEFFraw\nb,"\uFEFFquoted"\nc,\uFEFF\uFEFFtwo', ','],
    ['a,b,c\n1,2\n3,4,5,6\n\n', ','],
    ['"open,field\nsecond', ','],
    [String.raw`a"b"c,d`, ','],
    [String.raw`""",x`, ','],
    [String.raw`line\nnext,tab\tend,carriage\rend,literal\\n,unknown\q,tail` + '\\', ','],
    [String.raw`\"n",\"\"n`, ','],
    ['id\tname\tnotes\r\n1\t"quoted\t tab"\t"line1\nline2"\r\n', '\t'],
    ['\t\t\n\t\n', '\t'],
    ['one,two\n'.repeat(1001) + 'late,wide,third\n', ','],
  ];
  let comparisons = 0;
  let cells = 0;
  const verify = (path, original, delimiter, mode) => {
    const text = mode === '--dump-normalized' ? normalize(original) : original;
    const expected = parseCsv(text, delimiter);
    const result = JSON.parse(
      execFileSync(benchmark, [mode, path], { maxBuffer: 128 * 1024 * 1024 }),
    );
    assert.deepEqual(result.rows, expected, `${mode}: ${path}`);
    assert.equal(result.recordCount, expected.length);
    assert.equal(
      result.columnCount,
      expected.reduce((max, row) => Math.max(max, row.length), 0),
    );
    comparisons++;
    cells += expected.reduce((sum, row) => sum + row.length, 0);
  };
  for (let index = 0; index < cases.length; index++) {
    const [text, delimiter] = cases[index];
    const path = join(scratch, `edge-${index}.${delimiter === '\t' ? 'tsv' : 'csv'}`);
    writeFileSync(path, text);
    verify(path, text, delimiter, '--dump-raw');
    verify(path, text, delimiter, '--dump-normalized');
  }
  const utf16Text = 'name,value\r\n東京,😀\r\n';
  const utf16Path = join(scratch, 'utf16.csv');
  writeFileSync(
    utf16Path,
    Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from(utf16Text, 'utf16le')]),
  );
  verify(utf16Path, utf16Text, ',', '--dump-normalized');
  for (const argument of args) {
    const path = resolve(argument);
    const text = readFileSync(path, 'utf8');
    const delimiter = path.endsWith('.tsv') ? '\t' : ',';
    verify(path, text, delimiter, '--dump-raw');
    verify(path, text, delimiter, '--dump-normalized');
  }
  process.stdout.write(
    JSON.stringify({
      pass: true,
      edgeCases: cases.length,
      encodingCases: 1,
      completeFixtures: args.length,
      comparisons,
      comparedCells: cells,
    }) + '\n',
  );
} finally {
  rmSync(scratch, { recursive: true, force: true });
}
