// Keeps docs/DESKTOP-LOGIN.md (the contract the Fluxgate Agent is built
// against) in step with the new-api desktop routes and error reasons.
//
//   node --test tools/contract-check/
//
// With FLUXGATE_AGENT_DIR pointing at a fluxgate_agent checkout it also
// prints, without failing, the client calls and reason codes the server
// does not provide. Set CONTRACT_STRICT_AGENT=1 to make that drift fail.
import test from "node:test";
import assert from "node:assert/strict";
import {
  serverRoutes,
  documentedRoutes,
  serverReasons,
  documentedReasons,
  agentContract,
  pathsOf
} from "./desktop-contract.mjs";

const minus = (a, b) => [...a].filter((x) => !b.has(x)).sort();

test("desktop route files only use router variables the checker can resolve", () => {
  const { routes, unresolved } = serverRoutes();
  assert.ok(routes.size > 0, "no desktop routes found under src/new-api/router/*desktop*.go");
  assert.deepEqual(unresolved, [], "extend ROOT_PREFIXES in tools/contract-check/desktop-contract.mjs");
});

test("every desktop route is in the docs/DESKTOP-LOGIN.md endpoint table", () => {
  const missing = minus(serverRoutes().routes, documentedRoutes());
  assert.deepEqual(missing, [], "add a row for each route to the Endpoints table in docs/DESKTOP-LOGIN.md");
});

test("every route in the docs endpoint table is served", () => {
  const stale = minus(documentedRoutes(), serverRoutes().routes);
  assert.deepEqual(stale, [], "remove or fix these rows in docs/DESKTOP-LOGIN.md, or register the routes");
});

test("every desktop error reason the server returns is documented", () => {
  const missing = minus(serverReasons(), documentedReasons());
  assert.deepEqual(missing, [], "document these reason codes in docs/DESKTOP-LOGIN.md");
});

test("parsers handle the documented table format", () => {
  const doc = "| Method and path | Auth |\n| --- | --- |\n| `GET|PUT /api/v1/x` | none |\n| `POST /api/v1/y` | bearer |\nsee `DESKTOP_FOO`.";
  assert.deepEqual([...documentedRoutes(doc)].sort(), ["GET /api/v1/x", "POST /api/v1/y", "PUT /api/v1/x"]);
  assert.deepEqual([...documentedReasons(doc)], ["DESKTOP_FOO"]);
});

const agentDir = process.env.FLUXGATE_AGENT_DIR;
test("Fluxgate Agent client drift report", { skip: agentDir ? false : "set FLUXGATE_AGENT_DIR to compare with the client" }, () => {
  const client = agentContract(agentDir);
  const served = pathsOf(serverRoutes().routes);
  // Client paths carry query strings in template literals; compare the path part only.
  const unserved = minus(new Set([...client.paths].map((p) => p.split("?")[0])), served);
  const unemitted = minus(client.reasons, serverReasons());
  console.log(`client paths not served by new-api (${unserved.length}):\n  ${unserved.join("\n  ") || "-"}`);
  console.log(`reason codes the client handles but the server never returns (${unemitted.length}):\n  ${unemitted.join("\n  ") || "-"}`);
  if (process.env.CONTRACT_STRICT_AGENT === "1") {
    assert.deepEqual(unserved, []);
    assert.deepEqual(unemitted, []);
  }
});
