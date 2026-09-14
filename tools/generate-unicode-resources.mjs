// Mechanical migration of the already reviewed, versioned Unicode model.
// No downloads, normalization, or host Unicode APIs alter the pinned data.
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const previous = '852fa67';
const read = path => execFileSync('git', ['show', `${previous}:${path}`], { cwd: root, maxBuffer: 16 * 1024 * 1024 });
const digest = value => createHash('sha256').update(value).digest('hex');
const output = (path, value) => writeFileSync(resolve(root, path), value);
mkdirSync(resolve(root, 'tools/resources'), { recursive: true });

for (const [file, name, columns] of [
  ['UnicodeNormalizationTables', 'normalization-16.0.0', { combiningClasses: 2, decompositions: 3, compositions: 3 }],
  ['UnicodeSegmentationTables_16_0_0', 'segmentation-16.0.0', { breakProperties: 3, extendedPictographic: 3, indicConjunctBreak: 3 }],
  ['UnicodeSegmentationTables_17_0_0', 'segmentation-17.0.0', { breakProperties: 3, extendedPictographic: 3, indicConjunctBreak: 3 }],
]) {
  const source = read(`toolchain/Sources/LemmaSwiftUnicode/Generated/${file}.swift`).toString();
  const unicodeVersion = source.match(/static let unicodeVersion = "([^"]+)"/)[1];
  const fingerprint = source.match(/static let fingerprint = "([^"]+)"/)[1];
  const tables = {}, rows = [];
  for (const [key, width] of Object.entries(columns)) {
    const body = source.match(new RegExp(`static let ${key}: \\[UInt32\\] = \\[([\\s\\S]*?)\\n  \\]`))[1];
    const values = [...body.matchAll(/0x[0-9A-Fa-f]+/g)].map(([value]) => Number(value));
    if (values.length % width) throw new Error(`Malformed ${key}`);
    tables[key] = values;
    rows.push(Array.from({ length: values.length / width }, (_, i) => values.slice(i * width, (i + 1) * width)));
  }
  // Identical to the original generator's Python repr(tuple(lists-of-tuples)).
  const identity = `${unicodeVersion}\n(${rows.map(table => `[${table.map(row => `(${row.join(', ')})`).join(', ')}]`).join(', ')})`;
  if (digest(identity) !== fingerprint) throw new Error(`Fingerprint mismatch: ${file}`);
  const sourceDigests = Object.fromEntries([...source.matchAll(/"([^"]+\.txt)": "([0-9a-f]{64})"/g)].map(([, path, hash]) => [path, hash]));
  const resource = JSON.stringify({ unicodeVersion, fingerprint, sourceDigests, ...tables }) + '\n';
  output(`tools/resources/${name}.json`, resource);
  console.log(`${name}: ${fingerprint} resource ${digest(resource)}`);
}

for (const file of ['NormalizationTest.txt', 'GraphemeBreakTest-16.0.0.txt', 'GraphemeBreakTest-17.0.0.txt']) {
  const bytes = read(`toolchain/Tests/LemmaSwiftUnicodeTests/Fixtures/${file}`);
  output(`tools/fixtures/${file}`, bytes);
  // Runtime conformance is a checked admission condition, not a test-only promise.
  output(`tools/resources/${file}`, bytes);
  console.log(`${file}: ${digest(bytes)}`);
}
