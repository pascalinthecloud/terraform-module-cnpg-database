#!/usr/bin/env node
// Checks the reference pages against the module:
//   - every input, every field of an object input and every output is documented
//   - nothing is documented that the module no longer has
//   - the documented types and the sensitivity of outputs match
//
// Usage: node docs/scripts/check-reference.mjs [module-dir]
// The module directory defaults to the repository root.

import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(process.argv[2] ?? join(dirname(fileURLToPath(import.meta.url)), '../..'));
const refDir = join(root, 'docs/src/content/docs/reference');
const problems = [];

// ---------------------------------------------------------------------------
// HCL: just enough to read variable types and output blocks.

function tokenize(src, file) {
  const toks = [];
  let i = 0;
  while (i < src.length) {
    const c = src[i];
    if (/\s/.test(c)) { i++; continue; }
    if (c === '#' || (c === '/' && src[i + 1] === '/')) {
      while (i < src.length && src[i] !== '\n') i++;
      continue;
    }
    if (c === '/' && src[i + 1] === '*') {
      const end = src.indexOf('*/', i + 2);
      i = end < 0 ? src.length : end + 2;
      continue;
    }
    if (c === '<' && src[i + 1] === '<') {
      const m = /^<<-?([A-Za-z_]\w*)[^\n]*\n/.exec(src.slice(i));
      if (m) {
        const rest = src.slice(i + m[0].length);
        const end = new RegExp(`^[ \\t]*${m[1]}[ \\t]*$`, 'm').exec(rest);
        if (!end) throw new Error(`${file}: unterminated heredoc ${m[1]}`);
        toks.push({ t: 'str', v: rest.slice(0, end.index) });
        i += m[0].length + end.index + end[0].length;
        continue;
      }
    }
    if (c === '"') {
      // Interpolations may hold strings of their own: "${replace(x, "-", "_")}"
      let j = i + 1;
      let depth = 0;
      while (j < src.length && (src[j] !== '"' || depth > 0)) {
        if (src[j] === '\\') j++;
        else if (src[j] === '$' && src[j + 1] === '{') { depth++; j++; }
        else if (src[j] === '}' && depth > 0) depth--;
        j++;
      }
      toks.push({ t: 'str', v: src.slice(i + 1, j) });
      i = j + 1;
      continue;
    }
    const word = /^[A-Za-z_][\w-]*/.exec(src.slice(i, i + 200));
    if (word) { toks.push({ t: 'id', v: word[0] }); i += word[0].length; continue; }
    const num = /^\d[\d.eE+-]*/.exec(src.slice(i, i + 50));
    if (num) { toks.push({ t: 'num', v: num[0] }); i += num[0].length; continue; }
    toks.push({ t: 'p', v: c });
    i++;
  }
  return toks;
}

function expect(ts, p, v) {
  if (ts[p]?.v !== v) throw new Error(`expected "${v}", found "${ts[p]?.v}"`);
  return p + 1;
}

// Skips a default value inside optional(...), up to the closing ")".
function skipExpr(ts, p) {
  let depth = 0;
  for (; p < ts.length; p++) {
    const v = ts[p].t === 'p' ? ts[p].v : null;
    if (v === '(' || v === '[' || v === '{') depth++;
    else if (v === ')' && depth === 0) return p;
    else if (v === ')' || v === ']' || v === '}') depth--;
  }
  throw new Error('unterminated default value');
}

function parseType(ts, p) {
  const tok = ts[p];
  if (tok?.t !== 'id') throw new Error(`expected a type, found "${tok?.v}"`);
  if (['string', 'number', 'bool', 'any'].includes(tok.v)) return [{ k: tok.v }, p + 1];
  p = expect(ts, p + 1, '(');
  switch (tok.v) {
    case 'object': {
      p = expect(ts, p, '{');
      const attrs = [];
      while (ts[p]?.v !== '}') {
        const key = ts[p].v;
        let type;
        [type, p] = parseType(ts, expect(ts, p + 1, '='));
        attrs.push([key, type]);
        if (ts[p]?.v === ',') p++;
      }
      return [{ k: 'object', attrs }, expect(ts, p + 1, ')')];
    }
    case 'optional': {
      let of;
      [of, p] = parseType(ts, p);
      if (ts[p]?.v === ',') p = skipExpr(ts, p + 1);
      return [{ k: 'optional', of }, expect(ts, p, ')')];
    }
    case 'list':
    case 'set':
    case 'map': {
      let of;
      [of, p] = parseType(ts, p);
      return [{ k: tok.v, of }, expect(ts, p, ')')];
    }
    default:
      throw new Error(`unsupported type constructor ${tok.v}()`);
  }
}

const unwrap = (t) => (t.k === 'optional' ? unwrap(t.of) : t);
const typeName = (t) => {
  t = unwrap(t);
  return t.of ? `${t.k}(${typeName(t.of)})` : t.k;
};
const isObjectList = (t) => ['list', 'set'].includes(t.k) && unwrap(t.of).k === 'object';

// path -> { type, leaf }; nested objects as a.b, lists of objects as a[].b
function collectFields(obj, prefix, out) {
  for (const [key, raw] of unwrap(obj).attrs) {
    const t = unwrap(raw);
    const path = prefix + key;
    if (t.k === 'object') {
      out.set(path, { leaf: false });
      collectFields(t, `${path}.`, out);
    } else if (isObjectList(t)) {
      out.set(path, { leaf: false });
      collectFields(t.of, `${path}[].`, out);
    } else {
      out.set(path, { leaf: true, type: typeName(t) });
    }
  }
  return out;
}

// Top-level blocks: variable "x" { type = ... } and output "x" { sensitive = ... }
function readModule(dir) {
  const variables = new Map();
  const outputs = new Map();
  for (const file of readdirSync(dir).filter((f) => f.endsWith('.tf')).sort()) {
    const ts = tokenize(readFileSync(join(dir, file), 'utf8'), file);
    let depth = 0;
    for (let p = 0; p < ts.length; p++) {
      const tok = ts[p];
      if (tok.t === 'p' && tok.v === '{') depth++;
      if (tok.t === 'p' && tok.v === '}') depth--;
      if (depth !== 0 || tok.t !== 'id' || !['variable', 'output'].includes(tok.v)) continue;
      if (ts[p + 1]?.t !== 'str' || ts[p + 2]?.v !== '{') continue;
      const name = ts[p + 1].v;
      const block = { type: null, sensitive: false };
      let d = 0;
      let q = p + 2;
      for (; q < ts.length; q++) {
        if (ts[q].t === 'p' && ts[q].v === '{') d++;
        else if (ts[q].t === 'p' && ts[q].v === '}') { if (--d === 0) break; }
        else if (d === 1 && ts[q].t === 'id' && ts[q + 1]?.v === '=') {
          try {
            if (ts[q].v === 'type' && tok.v === 'variable') [block.type] = parseType(ts, q + 2);
          } catch (e) {
            throw new Error(`${file}: variable "${name}": ${e.message}`);
          }
          if (ts[q].v === 'sensitive') block.sensitive = ts[q + 2]?.v === 'true';
        }
      }
      (tok.v === 'variable' ? variables : outputs).set(name, block);
      p = q;
    }
  }
  return { variables, outputs };
}

// ---------------------------------------------------------------------------
// Markdown tables: rows keyed by the first `code` span of their first cell.

function readTables(file) {
  const rows = [];
  let section = '';
  let header = null;
  for (const line of readFileSync(file, 'utf8').split('\n')) {
    const h2 = /^## (.+)$/.exec(line);
    if (h2) section = h2[1].trim();
    if (!line.startsWith('|')) { header = null; continue; }
    const cells = line.trim().replace(/^\||\|$/g, '').split('|').map((c) => c.trim());
    if (!header) { header = cells.map((c) => c.toLowerCase()); continue; }
    if (cells.every((c) => /^:?-+:?$/.test(c))) continue;
    const name = /`([^`]+)`/.exec(cells[0])?.[1];
    if (!name) continue;
    const col = (h) => (header.includes(h) ? cells[header.indexOf(h)].replace(/`/g, '') : undefined);
    rows.push({ section, name, type: col('type'), sensitive: col('sensitive') });
  }
  return rows;
}

// ---------------------------------------------------------------------------

const { variables, outputs } = readModule(root);
const inputsFile = 'docs/src/content/docs/reference/inputs.md';
const outputsFile = 'docs/src/content/docs/reference/outputs.md';
const inputRows = readTables(join(refDir, 'inputs.md'));
const outputRows = readTables(join(refDir, 'outputs.md'));

// Inputs overview: the table before the first section.
const overview = new Set(inputRows.filter((r) => r.section === '').map((r) => r.name));
for (const name of variables.keys()) {
  if (!overview.has(name)) problems.push(`${inputsFile}: input "${name}" is missing from the overview table`);
}
for (const name of overview) {
  if (!variables.has(name)) problems.push(`${inputsFile}: the overview lists "${name}", which is not an input`);
}

// One section per object input with all its fields.
let fieldCount = 0;
const sections = new Set();
for (const [name, { type }] of variables) {
  if (!type) { problems.push(`variable "${name}" has no type`); continue; }
  const t = unwrap(type);
  const obj = t.k === 'object' ? t : isObjectList(t) ? t.of : null;
  if (!obj) continue;
  sections.add(name);
  const fields = collectFields(obj, '', new Map());
  const documented = new Map(inputRows.filter((r) => r.section === name).map((r) => [r.name, r]));
  for (const [path, f] of fields) {
    if (!f.leaf) continue;
    fieldCount++;
    const row = documented.get(path);
    if (!row) problems.push(`${inputsFile}: ${name}.${path} is not documented in "## ${name}"`);
    else if (row.type !== undefined && row.type !== f.type) {
      problems.push(`${inputsFile}: ${name}.${path} is documented as "${row.type}", the module has "${f.type}"`);
    }
  }
  for (const path of documented.keys()) {
    if (!fields.has(path)) problems.push(`${inputsFile}: "## ${name}" documents "${path}", which ${name} does not have`);
  }
}
for (const section of new Set(inputRows.map((r) => r.section))) {
  if (section && !sections.has(section)) {
    problems.push(`${inputsFile}: section "## ${section}" has a table, but there is no object input "${section}"`);
  }
}

// Outputs, with their sensitivity.
const documentedOutputs = new Map(outputRows.map((r) => [r.name, r]));
for (const [name, { sensitive }] of outputs) {
  const row = documentedOutputs.get(name);
  if (!row) { problems.push(`${outputsFile}: output "${name}" is not documented`); continue; }
  const expected = sensitive ? 'Yes' : 'No';
  if (row.sensitive !== undefined && row.sensitive !== expected) {
    problems.push(`${outputsFile}: "${name}" is documented with Sensitive "${row.sensitive}", the module says "${expected}"`);
  }
}
for (const name of documentedOutputs.keys()) {
  if (!outputs.has(name)) problems.push(`${outputsFile}: "${name}" is documented, but there is no such output`);
}

if (problems.length) {
  console.error(`The reference pages do not match the module:\n\n- ${problems.join('\n- ')}\n`);
  console.error('Update docs/src/content/docs/reference/ along with the change to the module.');
  process.exit(1);
}
console.log(`Reference pages match the module: ${variables.size} inputs with ${fieldCount} fields, ${outputs.size} outputs.`);
