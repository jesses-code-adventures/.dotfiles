#!/usr/bin/env bash
set -euo pipefail

use_workmux="false"

usage() {
  echo "usage: handle-issue.bash [--workmux] <issue_number>" >&2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --workmux)
      use_workmux="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      usage
      exit 1
      ;;
    *)
      break
      ;;
  esac
done

if [ "$#" -ne 1 ]; then
  usage
  exit 1
fi

issue_number="$1"

if ! [[ "$issue_number" =~ ^[0-9]+$ ]]; then
  echo "error: issue_number must be numeric" >&2
  exit 1
fi

required_commands=(gh jq opencode git)
if [ "$use_workmux" = "true" ]; then
  required_commands+=(workmux)
fi

for cmd in "${required_commands[@]}"; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "error: required command not found: $cmd" >&2
    exit 1
  fi
done

issue_title="$(gh issue view "$issue_number" --json title --jq '.title')"
issue_url="$(gh issue view "$issue_number" --json url --jq '.url')"
issue_body="$(gh issue view "$issue_number" --json body --jq '.body')"

current_branch="$(git rev-parse --abbrev-ref HEAD)"

prompt="You are generating git and pull request metadata for a GitHub issue.
Return ONLY valid JSON with exactly these string fields:
- branch_name
- pr_title
- pr_body

Rules:
- branch_name: lowercase kebab-case, natural phrase, max 60 chars
- branch_name must NOT include numbers or the issue number
- pr_title: concise and actionable, do NOT include the issue number
- pr_body: short descriptive markdown text with no headings or subheadings
- pr_body must end with: Closes #${issue_number}

Issue:
- Number: ${issue_number}
- Title: ${issue_title}
- URL: ${issue_url}
- Current branch: ${current_branch}
- Body:
${issue_body}
"

ai_text="$(opencode run --format json --pure -- "$prompt" | jq -rs '[.[] | select(.type == "text") | .part.text] | join("")')"

generated="$(printf '%s' "$ai_text" | jq -er '.')"

branch_name="$(printf '%s' "$generated" | jq -r '.branch_name')"
pr_title="$(printf '%s' "$generated" | jq -r '.pr_title')"
pr_body="$(printf '%s' "$generated" | jq -r '.pr_body')"

if [ -z "$branch_name" ] || [ "$branch_name" = "null" ]; then
  echo "error: AI returned empty branch_name" >&2
  exit 1
fi

if [[ "$branch_name" =~ [0-9] ]]; then
  echo "error: AI returned invalid branch_name containing digits: $branch_name" >&2
  exit 1
fi

repo_name_with_owner="$(gh repo view --json nameWithOwner --jq '.nameWithOwner')"
branch_base="$branch_name"

branch_suffix() {
  local n="$1"
  local chars="abcdefghijklmnopqrstuvwxyz"
  local suffix=""

  while [ "$n" -gt 0 ]; do
    n=$((n - 1))
    suffix="${chars:$((n % 26)):1}${suffix}"
    n=$((n / 26))
  done

  printf '%s' "$suffix"
}

branch_exists() {
  local candidate="$1"

  if git show-ref --verify --quiet "refs/heads/${candidate}"; then
    return 0
  fi

  if gh api "repos/${repo_name_with_owner}/git/ref/heads/${candidate}" >/dev/null 2>&1; then
    return 0
  fi

  return 1
}

suffix_index=0
while branch_exists "$branch_name"; do
  suffix_index=$((suffix_index + 1))
  branch_name="${branch_base}-$(branch_suffix "$suffix_index")"
done

git checkout -b "$branch_name"

default_branch="$(gh repo view --json defaultBranchRef --jq '.defaultBranchRef.name')"
if [ "$(git rev-list --count "${default_branch}..HEAD")" -eq 0 ]; then
  default_ref="$(gh api "repos/${repo_name_with_owner}/git/ref/heads/${default_branch}")"
  default_sha="$(printf '%s' "$default_ref" | jq -r '.object.sha')"
  default_commit="$(gh api "repos/${repo_name_with_owner}/git/commits/${default_sha}")"
  default_tree_sha="$(printf '%s' "$default_commit" | jq -r '.tree.sha')"
  remote_start_sha="$(gh api \
    --method POST \
    "repos/${repo_name_with_owner}/git/commits" \
    -f "message=chore: start issue #${issue_number}" \
    -f "tree=${default_tree_sha}" \
    -F "parents[]=${default_sha}" \
    --jq '.sha')"
  gh api \
    --method POST \
    "repos/${repo_name_with_owner}/git/refs" \
    -f "ref=refs/heads/${branch_name}" \
    -f "sha=${remote_start_sha}" \
    >/dev/null
  git fetch origin "$branch_name"
  git reset --soft FETCH_HEAD
else
  head_sha="$(git rev-parse HEAD)"
  gh api \
    --method POST \
    "repos/${repo_name_with_owner}/git/refs" \
    -f "ref=refs/heads/${branch_name}" \
    -f "sha=${head_sha}" \
    >/dev/null
fi

tmp_body_file="$(mktemp)"
trap 'rm -f "$tmp_body_file"' EXIT
printf '%s\n' "$pr_body" > "$tmp_body_file"

gh issue edit "$issue_number" --add-assignee "@me"

pr_url="$(gh -R "$repo_name_with_owner" pr create --title "$pr_title" --body-file "$tmp_body_file" --assignee "@me" --head "$branch_name")"

if [ "$use_workmux" = "true" ]; then
  git checkout "$current_branch"
  workmux add "$branch_name" --open-if-exists
fi

git push -u origin "$branch_name"

echo "Created branch: $branch_name"
echo "Created PR: $pr_url"
echo "Issue assigned: #$issue_number"
