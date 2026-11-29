import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import { parse } from "yaml";

import { BASE_BRANCH } from "./lib/pr-queue.ts";
import { DRY_RUN_ON, DRY_RUN_VAR, HOW_TO_SET_IT, TOKEN_VAR, requireToken } from "./pr-queue.ts";

// Workflow is the part of pr-queue.yml these tests read.
interface Workflow {
  on: { push: { branches: string[] }; workflow_run: { workflows: string[]; types: string[] } };
  permissions: Record<string, string>;
  jobs: { advance: { environment: string; steps: { env?: Record<string, string> }[] } };
}

const workflow = parse(readFileSync(new URL("../workflows/pr-queue.yml", import.meta.url), "utf8")) as Workflow;
const ci = parse(readFileSync(new URL("../workflows/ci.yml", import.meta.url), "utf8")) as { name: string };

test("a token is passed through", () => {
  assert.equal(requireToken("t"), "t");
});

test("a missing token fails, naming the secret and how to set it", (t) => {
  const log = t.mock.method(console, "log", () => {});
  assert.throws(() => requireToken(undefined), new RegExp(TOKEN_VAR));
  assert.equal(log.mock.calls[0]?.arguments[0], HOW_TO_SET_IT);
});

test("the queue runs on a merge into its base and when CI finishes", () => {
  assert.deepEqual(workflow.on.push.branches, [BASE_BRANCH]);
  assert.deepEqual(workflow.on.workflow_run.workflows, [ci.name]);
  assert.deepEqual(workflow.on.workflow_run.types, ["completed"]);
});

test("GITHUB_TOKEN only reads", () => {
  for (const [scope, access] of Object.entries(workflow.permissions)) {
    assert.equal(access, "read", scope);
  }
});

test("the step hands the script the token and the dry-run switch it reads", () => {
  const env = workflow.jobs.advance.steps.map((step) => step.env ?? {}).find((e) => TOKEN_VAR in e);
  assert.ok(env, `no step sets ${TOKEN_VAR}`);
  assert.equal(env[TOKEN_VAR], `\${{ secrets.${TOKEN_VAR} }}`);
  assert.equal(env[DRY_RUN_VAR], `\${{ inputs.dryRun && '${DRY_RUN_ON}' || '' }}`);
  assert.ok(HOW_TO_SET_IT.includes(`--env ${workflow.jobs.advance.environment}`));
});
