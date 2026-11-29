// Advance the pull request queue by one step: rebase the next pull request
// with auto-merge on that is behind main. See lib/pr-queue.ts.
//
// Usage: GH_TOKEN=… PR_QUEUE_TOKEN=… GITHUB_REPOSITORY=… [DRY_RUN=true] node pr-queue.ts
//
// GH_TOKEN reads; PR_QUEUE_TOKEN does the one write, the rebase. It cannot be
// GITHUB_TOKEN: a push GITHUB_TOKEN makes starts no workflow, so the rebased
// branch would never get the checks auto-merge waits for.

import { info } from "./lib/actions.ts";
import { optionalEnv, requireEnv } from "./lib/env.ts";
import { gitHubFor } from "./lib/github.ts";
import { runMain } from "./lib/main.ts";
import { advance } from "./lib/pr-queue.ts";

// TOKEN_VAR is the secret, and the variable the step hands it in.
export const TOKEN_VAR = "PR_QUEUE_TOKEN";
// DRY_RUN_VAR names the variable that, set to DRY_RUN_ON, logs the rebase
// instead of making it.
export const DRY_RUN_VAR = "DRY_RUN";
export const DRY_RUN_ON = "true";

// HOW_TO_SET_IT says what the token needs and where it goes.
export const HOW_TO_SET_IT = `The pull request queue needs a token of its own. GITHUB_TOKEN cannot be used:
a branch it rebases starts no workflow, so the checks auto-merge waits for
would never run.

Create a fine-grained personal access token scoped to this repository with:

  Contents        read and write
  Pull requests   read and write
  Workflows       read and write   (most queued pull requests change a workflow)

Then store it as a secret of the \`pr-queue\` environment, which the workflow
reads it from. The environment has to exist before a secret can be set in it:

  gh api -X PUT 'repos/{owner}/{repo}/environments/pr-queue'
  gh secret set ${TOKEN_VAR} --env pr-queue`;

// requireToken is token, or throws, saying how to set it, when it is missing.
export function requireToken(token: string | undefined): string {
  if (token === undefined) {
    info(HOW_TO_SET_IT);
    throw new Error(`the ${TOKEN_VAR} secret is not set`);
  }
  return token;
}

async function main(): Promise<void> {
  const repository = requireEnv("GITHUB_REPOSITORY");
  const read = gitHubFor(requireEnv("GH_TOKEN"), repository);
  const rebase = gitHubFor(requireToken(optionalEnv(TOKEN_VAR)), repository);
  await advance({ read, rebase, dryRun: optionalEnv(DRY_RUN_VAR) === DRY_RUN_ON });
}

if (import.meta.main) {
  await runMain(main);
}
