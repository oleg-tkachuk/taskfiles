// A merge queue for a repository that cannot have GitHub's: one owned by a
// personal account. Protection on main is strict, so a pull request that is
// behind main cannot merge until it is rebased; this rebases them for it, one
// at a time, in the order auto-merge was turned on. Auto-merge does the merge
// once the rebased branch's checks pass, and that push to main runs this
// again for the next one.

import { info, warning } from "./actions.ts";
import type { GitHub } from "./github.ts";

// BASE_BRANCH is the branch the queue merges into.
export const BASE_BRANCH = "main";

// CheckState is a head commit's combined check state, as GitHub's
// statusCheckRollup reports it; NO_CHECKS stands for a commit with none.
export const CHECK_STATE = {
  success: "SUCCESS",
  pending: "PENDING",
  expected: "EXPECTED",
  failure: "FAILURE",
  error: "ERROR",
} as const;
export const NO_CHECKS = "NONE";
export type CheckState = (typeof CHECK_STATE)[keyof typeof CHECK_STATE] | typeof NO_CHECKS;

// RED_STATES are the check states of a pull request that cannot merge as it is.
const RED_STATES: ReadonlySet<CheckState> = new Set([CHECK_STATE.failure, CHECK_STATE.error]);
// RUNNING_STATES are the check states of one whose checks have not finished.
const RUNNING_STATES: ReadonlySet<CheckState> = new Set([CHECK_STATE.pending, CHECK_STATE.expected]);

// QueuedPull is an open pull request into BASE_BRANCH, as the queue reads it.
export interface QueuedPull {
  number: number;
  // id is the node id the rebase mutation takes.
  id: string;
  headOid: string;
  draft: boolean;
  // crossRepository is a pull request from a fork, whose branch this
  // repository's token may not push to.
  crossRepository: boolean;
  // autoMergeEnabledAt is when auto-merge was turned on, undefined when off.
  autoMergeEnabledAt: string | undefined;
  checks: CheckState;
}

// ACTION is what the queue does with one pull request.
export const ACTION = {
  // Up to date and red: a fix has to come from its author.
  skip: "skip",
  // Up to date with checks running: auto-merge lands it when they pass.
  wait: "wait",
  // Up to date, green, still open: auto-merge should land it; waited for,
  // and said so, since nothing else moves while it stays.
  stalled: "stalled",
  // Behind and not red: rebase it.
  rebase: "rebase",
  // Behind and red: the failure may be a stale base. Rebased only when no
  // healthy pull request is waiting.
  retry: "retry",
} as const;
export type Action = (typeof ACTION)[keyof typeof ACTION];

// classify is what to do with a pull request that is behind BASE_BRANCH or
// not, and whose checks are in state.
export function classify(behind: boolean, state: CheckState): Action {
  const red = RED_STATES.has(state);
  if (behind) {
    return red ? ACTION.retry : ACTION.rebase;
  }
  if (red) {
    return ACTION.skip;
  }
  return RUNNING_STATES.has(state) ? ACTION.wait : ACTION.stalled;
}

// queueOf is the pull requests the queue serves, in queue order: auto-merge
// on, not a draft, not from a fork — oldest auto-merge first, then lowest
// number. A fork's pull request with auto-merge on is logged and left out.
export function queueOf(pulls: readonly QueuedPull[]): QueuedPull[] {
  const queue: (QueuedPull & { autoMergeEnabledAt: string })[] = [];
  for (const pull of pulls) {
    if (pull.autoMergeEnabledAt === undefined || pull.draft) {
      continue;
    }
    if (pull.crossRepository) {
      info(`#${pull.number}: from a fork, which the queue cannot rebase — left out`);
      continue;
    }
    queue.push({ ...pull, autoMergeEnabledAt: pull.autoMergeEnabledAt });
  }
  return queue.sort((a, b) => a.autoMergeEnabledAt.localeCompare(b.autoMergeEnabledAt) || a.number - b.number);
}

// RebaseForbidden is GitHub refusing the rebase token itself, not this one
// rebase: every rebase would be refused alike, so it fails the run rather
// than pass each pull request over.
export class RebaseForbidden extends Error {
  override name = "RebaseForbidden";
}

// Queue is what advance needs: reads with one token, the rebase with another,
// whose push starts the pull request's checks.
export interface Queue {
  read: Pick<GitHub, "queuedPullRequests" | "behindBy">;
  rebase: Pick<GitHub, "rebasePullRequest">;
  dryRun: boolean;
}

// tryRebase rebases pull onto BASE_BRANCH and reports whether it did. A
// rebase GitHub refuses — a conflict, or a head that moved since it was
// read — is a warning, and the queue moves on. A token that may not rebase
// at all fails the run.
async function tryRebase(queue: Queue, pull: QueuedPull): Promise<boolean> {
  if (queue.dryRun) {
    info(`#${pull.number}: would rebase onto ${BASE_BRANCH} (dry run)`);
    return true;
  }
  try {
    await queue.rebase.rebasePullRequest(pull.id, pull.headOid);
  } catch (err) {
    if (err instanceof RebaseForbidden) {
      throw err;
    }
    warning(`#${pull.number}: rebase onto ${BASE_BRANCH} refused, passed over: ${err instanceof Error ? err.message : String(err)}`);
    return false;
  }
  info(`#${pull.number}: rebased onto ${BASE_BRANCH}; auto-merge lands it once its checks pass`);
  return true;
}

// advance moves the queue one step: it rebases the first pull request that
// needs it, unless one ahead of it is already on its way in. It returns the
// number of the pull request it rebased or waits on, undefined when none.
export async function advance(queue: Queue): Promise<number | undefined> {
  const pulls = queueOf(await queue.read.queuedPullRequests(BASE_BRANCH));
  info(`queue: ${pulls.length === 0 ? "empty" : pulls.map((pull) => `#${pull.number}`).join(" ")}`);
  const retries: QueuedPull[] = [];
  for (const pull of pulls) {
    const behind = (await queue.read.behindBy(BASE_BRANCH, pull.headOid)) > 0;
    const action = classify(behind, pull.checks);
    switch (action) {
      case ACTION.skip:
        info(`#${pull.number}: up to date and its checks are red (${pull.checks}) — passed over until it is fixed`);
        continue;
      case ACTION.wait:
        info(`#${pull.number}: up to date, checks running (${pull.checks}) — waiting for auto-merge`);
        return pull.number;
      case ACTION.stalled:
        warning(`#${pull.number}: up to date and green (${pull.checks}) but not merged — the queue waits behind it; check what auto-merge is waiting for`);
        return pull.number;
      case ACTION.retry:
        info(`#${pull.number}: behind ${BASE_BRANCH} and red (${pull.checks}) — retried if nothing healthy is waiting`);
        retries.push(pull);
        continue;
      case ACTION.rebase:
        if (await tryRebase(queue, pull)) {
          return pull.number;
        }
        continue;
    }
  }
  for (const pull of retries) {
    if (await tryRebase(queue, pull)) {
      return pull.number;
    }
  }
  info("queue: nothing to advance");
  return undefined;
}
