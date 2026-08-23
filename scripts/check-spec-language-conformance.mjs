#!/usr/bin/env node

// Runs LemmaScript's parser over the same corpus that LemmaSwift's Swift test target consumes.
// The expected canonical tree is tool-neutral; surface-only LemmaSwift extensions opt out via
// `implementations` in the corpus instead of being presented as shared semantics.

import { readFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";
import { pathToFileURL, fileURLToPath } from "node:url";

const scriptDirectory = dirname(fileURLToPath(import.meta.url));
const repositoryRoot = resolve(scriptDirectory, "..");
const lemmaScriptRoot = process.env.LEMMASCRIPT
  ? resolve(process.env.LEMMASCRIPT)
  : resolve(repositoryRoot, "../LemmaScript");
const corpusPath = resolve(
  repositoryRoot,
  "examples/Comparison/spec-language-conformance.json",
);
const parserPath = resolve(lemmaScriptRoot, "tools/dist/specparser.js");

const corpus = JSON.parse(await readFile(corpusPath, "utf8"));
const { parseExpr } = await import(pathToFileURL(parserPath));
let failures = 0;

for (const testCase of corpus.cases) {
  if (testCase.implementations && !testCase.implementations.includes("lemmascript")) {
    continue;
  }

  try {
    const expression = parseExpr(testCase.source);
    if (testCase.outcome === "reject") {
      console.error(`${testCase.id}: LemmaScript unexpectedly accepted the expression`);
      failures += 1;
      continue;
    }
    const actual = canonicalShape(expression);
    if (actual !== testCase.canonical) {
      console.error(
        `${testCase.id}: LemmaScript produced ${actual}; expected ${testCase.canonical}`,
      );
      failures += 1;
    }
  } catch (error) {
    if (testCase.outcome !== "reject") {
      console.error(`${testCase.id}: LemmaScript rejected the expression: ${error}`);
      failures += 1;
    }
  }
}

if (failures > 0) {
  process.exitCode = 1;
} else {
  console.log("LemmaScript matches the shared specification-language corpus.");
}

function canonicalShape(expression) {
  switch (expression.kind) {
    case "var":
      return expression.name === "undefined"
        ? "undefined"
        : `identifier:${expression.name}`;
    case "num":
      return `integer:${expression.value}`;
    case "str":
      return `string:${expression.value}`;
    case "bool":
      return `boolean:${expression.value}`;
    case "result":
      return "result";
    case "unop":
      return `unary:${expression.op}(${canonicalShape(expression.expr)})`;
    case "binop":
      return `binary:${expression.op}(${canonicalShape(expression.left)},${canonicalShape(expression.right)})`;
    case "field":
      return `member:${expression.field}(${canonicalShape(expression.obj)})`;
    case "index":
      return `subscript(${canonicalShape(expression.obj)},${canonicalShape(expression.idx)})`;
    case "call":
      return `call(${[expression.fn, ...expression.args].map(canonicalShape).join(",")})`;
    case "forall":
    case "exists":
      return `quantifier:${expression.kind}(${expression.var}:${expression.varType ?? "int"},${canonicalShape(expression.body)})`;
    default:
      throw new Error(`No shared canonicalizer for LemmaScript node '${expression.kind}'`);
  }
}
