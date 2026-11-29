import assert from "node:assert/strict";
import { test, type TestContext } from "node:test";

import { fakeData, fakeGitHub, type FakeData } from "./fake-github.ts";
import { graphqlForbidden } from "./github.ts";
import { ACTION, BASE_BRANCH, CHECK_STATE, NO_CHECKS, RebaseForbidden, advance, classify, queueOf, type CheckState, type QueuedPull } from "./pr-queue.ts";

// pull is an open pull request with auto-merge on since minute, from this
// repository, its head named after its number.
function pull(number: number, minute: number, checks: CheckState, extra: Partial<QueuedPull> = {}): QueuedPull {
  return {
    number,
    id: `PR_${number}`,
    headOid: `sha${number}`,
    draft: false,
    crossRepository: false,
    autoMergeEnabledAt: `2026-11-29T10:${String(minute).padStart(2, "0")}:00Z`,
    checks,
    ...extra,
  };
}

// queued is a repository whose open pull requests into main are pulls, with
// those named in behind behind it.
function queued(pulls: QueuedPull[], behind: number[] = []): FakeData {
  const data = fakeData();
  data.openPulls.set(BASE_BRANCH, pulls);
  for (const number of behind) {
    data.behind.set(`sha${number}`, 1);
  }
  return data;
}

// run advances the queue on data, its log silenced, and returns what it
// logged.
async function run(t: TestContext, data: FakeData, dryRun = false): Promise<{ result: number | undefined; log: string[] }> {
  const log = t.mock.method(console, "log", () => {});
  const github = fakeGitHub(data);
  const result = await advance({ read: github, rebase: github, dryRun });
  return { result, log: log.mock.calls.map((call) => String(call.arguments[0])) };
}

test("classify: every cell of behind × check state", () => {
  const cases: [boolean, CheckState, string][] = [
    [false, CHECK_STATE.failure, ACTION.skip],
    [false, CHECK_STATE.error, ACTION.skip],
    [false, CHECK_STATE.pending, ACTION.wait],
    [false, CHECK_STATE.expected, ACTION.wait],
    [false, CHECK_STATE.success, ACTION.stalled],
    [false, NO_CHECKS, ACTION.stalled],
    [true, CHECK_STATE.success, ACTION.rebase],
    [true, CHECK_STATE.pending, ACTION.rebase],
    [true, CHECK_STATE.expected, ACTION.rebase],
    [true, NO_CHECKS, ACTION.rebase],
    [true, CHECK_STATE.failure, ACTION.retry],
    [true, CHECK_STATE.error, ACTION.retry],
  ];
  for (const [behind, state, want] of cases) {
    assert.equal(classify(behind, state), want, `behind=${behind} ${state}`);
  }
});

test("queueOf: auto-merge on, no draft, no fork, oldest auto-merge first", (t) => {
  t.mock.method(console, "log", () => {});
  const pulls = [
    pull(5, 30, CHECK_STATE.success),
    pull(3, 10, CHECK_STATE.success),
    pull(4, 10, CHECK_STATE.success),
    pull(6, 0, CHECK_STATE.success, { autoMergeEnabledAt: undefined }),
    pull(7, 0, CHECK_STATE.success, { draft: true }),
    pull(8, 0, CHECK_STATE.success, { crossRepository: true }),
  ];
  assert.deepEqual(queueOf(pulls).map((p) => p.number), [3, 4, 5]);
});

test("rebases the first pull request that is behind, and only it", async (t) => {
  const data = queued([pull(1, 0, CHECK_STATE.success), pull(2, 1, CHECK_STATE.success)], [1, 2]);
  const { result } = await run(t, data);
  assert.equal(result, 1);
  assert.deepEqual(data.rebased, ["PR_1"]);
});

test("waits behind a pull request whose checks are running", async (t) => {
  const data = queued([pull(1, 0, CHECK_STATE.pending), pull(2, 1, CHECK_STATE.success)], [2]);
  const { result } = await run(t, data);
  assert.equal(result, 1);
  assert.deepEqual(data.rebased, []);
});

test("warns, and waits, behind a green pull request that has not merged", async (t) => {
  const data = queued([pull(1, 0, CHECK_STATE.success), pull(2, 1, CHECK_STATE.success)], [2]);
  const { result, log } = await run(t, data);
  assert.equal(result, 1);
  assert.deepEqual(data.rebased, []);
  assert.ok(log.some((line) => line.startsWith("::warning::#1: up to date and green")));
});

test("passes over a red pull request that is up to date", async (t) => {
  const data = queued([pull(1, 0, CHECK_STATE.failure), pull(2, 1, CHECK_STATE.success)], [2]);
  const { result } = await run(t, data);
  assert.equal(result, 2);
  assert.deepEqual(data.rebased, ["PR_2"]);
});

test("a red pull request that is behind waits for the healthy ones", async (t) => {
  const data = queued([pull(1, 0, CHECK_STATE.failure), pull(2, 1, CHECK_STATE.success)], [1, 2]);
  await run(t, data);
  assert.deepEqual(data.rebased, ["PR_2"]);
});

test("a red pull request that is behind is retried when nothing healthy waits", async (t) => {
  const data = queued([pull(1, 0, CHECK_STATE.failure), pull(2, 1, CHECK_STATE.error)], [1, 2]);
  const { result } = await run(t, data);
  assert.equal(result, 1);
  assert.deepEqual(data.rebased, ["PR_1"]);
});

test("a refused rebase is a warning, and the next pull request is rebased", async (t) => {
  const data = queued([pull(1, 0, CHECK_STATE.success), pull(2, 1, CHECK_STATE.success)], [1, 2]);
  data.refuseRebase.add("PR_1");
  const { result, log } = await run(t, data);
  assert.equal(result, 2);
  assert.deepEqual(data.rebased, ["PR_2"]);
  assert.ok(log.some((line) => line.startsWith("::warning::#1: rebase onto main refused")));
});

test("a token GitHub forbids fails the run instead of passing pull requests over", async (t) => {
  const data = queued([pull(1, 0, CHECK_STATE.success), pull(2, 1, CHECK_STATE.success)], [1, 2]);
  data.forbidRebase = true;
  t.mock.method(console, "log", () => {});
  const github = fakeGitHub(data);
  await assert.rejects(advance({ read: github, rebase: github, dryRun: false }), RebaseForbidden);
  assert.deepEqual(data.rebased, []);
});

test("graphqlForbidden: only a FORBIDDEN entry in a GraphQL errors list", () => {
  const forbidden = Object.assign(new Error("Request failed"), { errors: [{ type: "FORBIDDEN", message: "Resource not accessible by personal access token" }] });
  const conflict = Object.assign(new Error("Request failed"), { errors: [{ type: "UNPROCESSABLE", message: "merge conflict" }] });
  assert.equal(graphqlForbidden(forbidden), true);
  assert.equal(graphqlForbidden(conflict), false);
  assert.equal(graphqlForbidden(new Error("network")), false);
  assert.equal(graphqlForbidden(undefined), false);
});

test("every rebase refused leaves the queue where it is", async (t) => {
  const data = queued([pull(1, 0, CHECK_STATE.success)], [1]);
  data.refuseRebase.add("PR_1");
  const { result, log } = await run(t, data);
  assert.equal(result, undefined);
  assert.equal(log.at(-1), "queue: nothing to advance");
});

test("an empty queue does nothing and says so", async (t) => {
  const data = queued([pull(1, 0, CHECK_STATE.success, { autoMergeEnabledAt: undefined })], [1]);
  const { result, log } = await run(t, data);
  assert.equal(result, undefined);
  assert.deepEqual(data.rebased, []);
  assert.deepEqual(log, ["queue: empty", "queue: nothing to advance"]);
});

test("a dry run rebases nothing and names what it would", async (t) => {
  const data = queued([pull(1, 0, CHECK_STATE.success)], [1]);
  const { result, log } = await run(t, data, true);
  assert.equal(result, 1);
  assert.deepEqual(data.rebased, []);
  assert.ok(log.includes("#1: would rebase onto main (dry run)"));
});
