#!/bin/sh
# Refuse direct local pushes to protected trunk branches (main, develop).
#
# Why this exists: GitHub branch protection can be bypassed accidentally when a
# developer or automation token carries repository/org admin scope. Blocking
# trunk targets in the local pre-push hook stops the push before a single Git
# object leaves the machine, regardless of remote token privileges.
#
# Supported invocation rails:
#   1. pre-commit (`stages: [pre-push]`): inspects PRE_COMMIT_REMOTE_BRANCH.
#   2. Direct Git `pre-push` hook stdin: inspects `<local_ref> <local_sha>
#      <remote_ref> <remote_sha>` lines when stdin is non-interactive.

set -eu

hook_remote_name=${1:-origin}

is_protected_ref() {
  case "$1" in
    refs/heads/main | main | refs/heads/develop | develop)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

block_push() {
  target_ref=$1
  remote_name=${PRE_COMMIT_REMOTE_NAME:-$hook_remote_name}
  echo "✋ Push blocked: direct push to protected trunk '${target_ref}' on '${remote_name}' is forbidden." >&2
  echo "" >&2
  echo "  Push a working branch instead and open a pull request:" >&2
  echo "    git checkout -b <agent>/<topic>" >&2
  echo "    git push -u origin <agent>/<topic>" >&2
  echo "" >&2
  echo "  Merging or pushing to main/develop requires Founder's explicit action." >&2
  exit 1
}

if [ -n "${PRE_COMMIT_REMOTE_BRANCH:-}" ]; then
  if is_protected_ref "$PRE_COMMIT_REMOTE_BRANCH"; then
    block_push "$PRE_COMMIT_REMOTE_BRANCH"
  fi
  exit 0
fi

if [ ! -t 0 ]; then
  while IFS=' ' read -r _local_ref _local_sha remote_ref _remote_sha || [ -n "${remote_ref:-}" ]; do
    [ -n "${remote_ref:-}" ] || continue
    if is_protected_ref "$remote_ref"; then
      block_push "$remote_ref"
    fi
  done
fi

exit 0
