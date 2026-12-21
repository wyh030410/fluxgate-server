#!/usr/bin/env node
// Intentionally silent: a plan may contain active API keys.
import { readFile, writeFile } from "node:fs/promises";
import { buildImportPlan } from "./migrate.mjs";

const [inputPath, outputPath, previousPath] = process.argv.slice(2);
if (!inputPath || !outputPath) {
  process.stderr.write("usage: node cli.mjs <snapshot.json> <restricted-plan.json> [previous-plan.json]\n");
  process.exitCode = 2;
} else {
  try {
    const snapshot = JSON.parse(await readFile(inputPath, "utf8"));
    const previous = previousPath ? JSON.parse(await readFile(previousPath, "utf8")) : undefined;
    await writeFile(outputPath, `${JSON.stringify(buildImportPlan(snapshot, previous), null, 2)}\n`, { encoding: "utf8", mode: 0o600 });
  } catch (error) {
    // Input validation errors contain only source references and field names.
    process.stderr.write(`cutover preflight failed: ${error.message}\n`);
    process.exitCode = 1;
  }
}
