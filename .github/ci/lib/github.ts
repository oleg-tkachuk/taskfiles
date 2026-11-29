// The GitHub API calls the workflows make, through Octokit.
//
// Octokit's default plugins retry a transient failure and wait out a rate
// limit, so one 5xx does not lose a release.

import { Octokit, RequestError } from "octokit";

import { NO_CHECKS, RebaseForbidden, type CheckState, type QueuedPull } from "./pr-queue.ts";
import type { PullRequest } from "./release-notes.ts";

// NOT_FOUND is the status GitHub answers for a release or ref that is not
// there.
const NOT_FOUND = 404;
// UNPROCESSABLE is the status GitHub answers for a request it validated and
// refused.
const UNPROCESSABLE = 422;
// ALREADY_EXISTS is the validation code GitHub gives a second release for one
// tag.
const ALREADY_EXISTS = "already_exists";

// GitHub is what a command asks of the repository it runs for.
export interface GitHub {
  // dispatch sends a repository_dispatch event of eventType with payload.
  dispatch(eventType: string, payload: Record<string, string>): Promise<void>;
  // runWorkflow starts workflow on ref with inputs.
  runWorkflow(workflow: string, ref: string, inputs: Record<string, string>): Promise<void>;
  // tagExists reports whether the repository holds tag.
  tagExists(tag: string): Promise<boolean>;
  // releaseExists reports whether a release is published for tag.
  releaseExists(tag: string): Promise<boolean>;
  // pullRequestsFor lists the merged pull requests that brought commit sha.
  pullRequestsFor(sha: string): Promise<PullRequest[]>;
  // addLabels puts labels on pull request number, creating any the
  // repository does not have yet.
  addLabels(number: number, labels: string[]): Promise<void>;
  // generateNotes is the notes GitHub writes for tag from the pull requests
  // merged since previous — or since the release before it, when undefined.
  generateNotes(tag: string, previous: string | undefined): Promise<string>;
  // createRelease publishes a release for tag with notes as its body. It is
  // false when tag already has a release.
  createRelease(tag: string, notes: string): Promise<boolean>;
  // queuedPullRequests lists the open pull requests into base.
  queuedPullRequests(base: string): Promise<QueuedPull[]>;
  // behindBy is how many commits base has that sha does not.
  behindBy(base: string, sha: string): Promise<number>;
  // rebasePullRequest rebases the pull request with node id onto its base,
  // refused when its head is no longer expectedHeadOid.
  rebasePullRequest(id: string, expectedHeadOid: string): Promise<void>;
}

// OPEN_PULLS_QUERY reads the open pull requests into a base branch, a page
// at a time.
const OPEN_PULLS_QUERY = `
query($owner: String!, $repo: String!, $base: String!, $cursor: String) {
  repository(owner: $owner, name: $repo) {
    pullRequests(states: OPEN, baseRefName: $base, first: 100, after: $cursor) {
      nodes {
        number
        id
        headRefOid
        isDraft
        isCrossRepository
        autoMergeRequest { enabledAt }
        commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
      }
      pageInfo { hasNextPage endCursor }
    }
  }
}`;

// OpenPull is one node of OPEN_PULLS_QUERY.
interface OpenPull {
  number: number;
  id: string;
  headRefOid: string;
  isDraft: boolean;
  isCrossRepository: boolean;
  autoMergeRequest: { enabledAt: string } | null;
  commits: { nodes: { commit: { statusCheckRollup: { state: CheckState } | null } }[] };
}

// REBASE_MUTATION rebases a pull request's branch onto its base, the only
// update that keeps it mergeable under required linear history.
const REBASE_MUTATION = `
mutation($id: ID!, $head: GitObjectID!) {
  updatePullRequestBranch(input: { pullRequestId: $id, expectedHeadOid: $head, updateMethod: REBASE }) {
    pullRequest { number }
  }
}`;

// GRAPHQL_FORBIDDEN is the type GraphQL gives an error the token is not
// permitted to cause.
const GRAPHQL_FORBIDDEN = "FORBIDDEN";

// graphqlForbidden reports whether err is a GraphQL response refusing the
// token: an error carrying an errors list with a FORBIDDEN entry.
export function graphqlForbidden(err: unknown): boolean {
  if (typeof err !== "object" || err === null || !("errors" in err) || !Array.isArray(err.errors)) {
    return false;
  }
  return err.errors.some((e: unknown) => typeof e === "object" && e !== null && "type" in e && e.type === GRAPHQL_FORBIDDEN);
}

// splitRepository is owner and name of an owner/name repository.
export function splitRepository(repository: string): { owner: string; repo: string } {
  const [owner, repo, ...rest] = repository.split("/");
  if (owner === undefined || owner === "" || repo === undefined || repo === "" || rest.length > 0) {
    throw new Error(`${repository} is not an owner/name repository`);
  }
  return { owner, repo };
}

// found turns a 404 into false and passes any other failure on.
async function found(request: Promise<unknown>): Promise<boolean> {
  try {
    await request;
    return true;
  } catch (err) {
    if (err instanceof RequestError && err.status === NOT_FOUND) {
      return false;
    }
    throw err;
  }
}

// alreadyExists reports whether err is GitHub refusing to create something
// that is already there.
export function alreadyExists(err: unknown): boolean {
  if (!(err instanceof RequestError) || err.status !== UNPROCESSABLE) {
    return false;
  }
  const data = err.response?.data as { errors?: { code?: string }[] } | undefined;
  return data?.errors?.some((e) => e.code === ALREADY_EXISTS) ?? false;
}

// gitHubFor is the real API for repository, authenticated with token.
export function gitHubFor(token: string, repository: string): GitHub {
  const octokit = new Octokit({ auth: token });
  const where = splitRepository(repository);
  return {
    async dispatch(eventType, payload) {
      await octokit.rest.repos.createDispatchEvent({ ...where, event_type: eventType, client_payload: payload });
    },
    async runWorkflow(workflow, ref, inputs) {
      await octokit.rest.actions.createWorkflowDispatch({ ...where, workflow_id: workflow, ref, inputs });
    },
    tagExists: (tag) => found(octokit.rest.git.getRef({ ...where, ref: `tags/${tag}` })),
    releaseExists: (tag) => found(octokit.rest.repos.getReleaseByTag({ ...where, tag })),
    async pullRequestsFor(sha) {
      const { data } = await octokit.rest.repos.listPullRequestsAssociatedWithCommit({ ...where, commit_sha: sha });
      return data
        .filter((pull) => pull.merged_at !== null)
        .map((pull) => ({ number: pull.number, title: pull.title, body: pull.body ?? "", labels: pull.labels.map((label) => label.name) }));
    },
    async addLabels(number, labels) {
      await octokit.rest.issues.addLabels({ ...where, issue_number: number, labels });
    },
    async generateNotes(tag, previous) {
      const { data } = await octokit.rest.repos.generateReleaseNotes({
        ...where,
        tag_name: tag,
        ...(previous === undefined ? {} : { previous_tag_name: previous }),
      });
      return data.body;
    },
    async createRelease(tag, notes) {
      try {
        await octokit.rest.repos.createRelease({ ...where, tag_name: tag, name: tag, body: notes });
        return true;
      } catch (err) {
        if (alreadyExists(err)) {
          return false;
        }
        throw err;
      }
    },
    async queuedPullRequests(base) {
      const result = await octokit.graphql.paginate<{ repository: { pullRequests: { nodes: OpenPull[] } } }>(OPEN_PULLS_QUERY, { ...where, base });
      return result.repository.pullRequests.nodes.map((pull) => ({
        number: pull.number,
        id: pull.id,
        headOid: pull.headRefOid,
        draft: pull.isDraft,
        crossRepository: pull.isCrossRepository,
        autoMergeEnabledAt: pull.autoMergeRequest?.enabledAt,
        checks: pull.commits.nodes[0]?.commit.statusCheckRollup?.state ?? NO_CHECKS,
      }));
    },
    async behindBy(base, sha) {
      const { data } = await octokit.rest.repos.compareCommitsWithBasehead({ ...where, basehead: `${base}...${sha}` });
      return data.behind_by;
    },
    async rebasePullRequest(id, expectedHeadOid) {
      try {
        await octokit.graphql(REBASE_MUTATION, { id, head: expectedHeadOid });
      } catch (err) {
        if (graphqlForbidden(err)) {
          throw new RebaseForbidden(`the rebase token may not rebase this pull request (${err instanceof Error ? err.message : String(err)}); it needs Contents, Pull requests and Workflows read and write on this repository`);
        }
        throw err;
      }
    },
  };
}
