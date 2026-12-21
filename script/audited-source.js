/**
 * Deploy guard: contracts are deployed only from the audited source.
 *
 * `release/2.1` is the release branch. Its contracts are the last audited
 * source, named by AUDITED_SOURCE_REF. `main` carries contract changes made
 * after the audit and must not be deployed to a production network.
 *
 * The check compares the files, not the branch name, so it gives the same
 * answer on any branch: it passes only while `src/` and the pinned libraries
 * in `lib/` are identical to the audited tag.
 *
 * After a new audit, change AUDITED_SOURCE_REF to the tag of the audited
 * commit. Nothing else needs to change.
 */

const { spawnSync } = require("child_process");
const path = require("path");

/** Tag of the last audited source (LPHAC report of 2025-12-24, see README). */
const AUDITED_SOURCE_REF = "v2.6.0";

/** What must be identical to the audited tag: the contracts and the pinned libraries. */
const AUDITED_PATHS = ["src", "lib"];

/** The branch contracts are deployed from. */
const RELEASE_BRANCH = "release/2.1";

/** Networks where unaudited source may be deployed, with ALLOW_UNAUDITED_DEPLOY=1. */
const TEST_NETWORKS = ["sepolia", "base-sepolia"];

const REPO_ROOT = path.join(__dirname, "..");

function git(args) {
  const result = spawnSync("git", args, { cwd: REPO_ROOT, encoding: "utf8" });
  if (result.error) {
    throw new Error(`Could not run git: ${result.error.message}`);
  }
  return result;
}

/**
 * Returns the files under AUDITED_PATHS that differ from the audited tag,
 * including uncommitted changes and new files that are not committed.
 */
function filesDifferentFromAudit() {
  const tag = git(["rev-parse", "--verify", "--quiet", `refs/tags/${AUDITED_SOURCE_REF}^{commit}`]);
  if (tag.status !== 0) {
    throw new Error(
      `The audited tag ${AUDITED_SOURCE_REF} is not in this checkout, so the source cannot be checked. Run: git fetch --tags`,
    );
  }

  const changed = git(["diff", "--name-only", AUDITED_SOURCE_REF, "--", ...AUDITED_PATHS]);
  if (changed.status !== 0) {
    throw new Error(`git diff against ${AUDITED_SOURCE_REF} failed: ${changed.stderr.trim()}`);
  }

  const untracked = git(["ls-files", "--others", "--exclude-standard", "--", "src"]);
  if (untracked.status !== 0) {
    throw new Error(`git ls-files failed: ${untracked.stderr.trim()}`);
  }

  return [...changed.stdout.split("\n"), ...untracked.stdout.split("\n")].filter(Boolean);
}

/**
 * Throws unless the contracts in this checkout are the audited source.
 * On a test network the check can be skipped with ALLOW_UNAUDITED_DEPLOY=1.
 * On every other network it cannot be skipped.
 */
function assertAuditedSource(network, { quiet = false } = {}) {
  const different = filesDifferentFromAudit();
  if (different.length === 0) {
    if (!quiet) {
      console.log(`✅ Contracts match the audited source (${AUDITED_SOURCE_REF}).`);
    }
    return;
  }

  if (TEST_NETWORKS.includes(network) && process.env.ALLOW_UNAUDITED_DEPLOY === "1") {
    console.warn(
      `⚠️  Deploying source that is NOT audited to ${network} (ALLOW_UNAUDITED_DEPLOY=1). ` +
        `${different.length} file(s) differ from ${AUDITED_SOURCE_REF}.`,
    );
    return;
  }

  const listed = different.slice(0, 20).map((file) => `   - ${file}`);
  if (different.length > 20) {
    listed.push(`   ... and ${different.length - 20} more`);
  }
  const testNetworkHint = TEST_NETWORKS.includes(network)
    ? `\n${network} is a test network: set ALLOW_UNAUDITED_DEPLOY=1 to deploy this source anyway.`
    : "";
  throw new Error(
    `Refusing to deploy to ${network}: the contracts are not the audited source (${AUDITED_SOURCE_REF}).\n` +
      `These files differ:\n${listed.join("\n")}\n` +
      `Check out ${RELEASE_BRANCH} and deploy from there.${testNetworkHint}`,
  );
}

module.exports = {
  AUDITED_SOURCE_REF,
  RELEASE_BRANCH,
  TEST_NETWORKS,
  filesDifferentFromAudit,
  assertAuditedSource,
};
