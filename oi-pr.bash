#!/usr/bin/env bash
set -euo pipefail

for cmd in gh jq fzf; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "error: required command not found: $cmd" >&2
    exit 1
  fi
done

issues_json="$(gh issue list --state open --search "-linked:pr no:assignee" --limit 100 --json number,title,url,body)"

if [ "$(printf '%s' "$issues_json" | jq 'length')" -eq 0 ]; then
  echo "No open unassigned issues found."
  exit 0
fi

selection_raw="$({
  printf '%s' "$issues_json" | jq -r '.[] | "#\(.number)\t\(.title)\t\(.url)"'
} | fzf --height=80% --layout=reverse --border --prompt="Issue > " --header="Enter: local branch | Ctrl-Y: workmux" --expect=enter,ctrl-y)"

selection_key="$(printf '%s\n' "$selection_raw" | sed -n '1p')"
selection="$(printf '%s\n' "$selection_raw" | sed -n '2p')"

if [ -z "${selection:-}" ]; then
  echo "No issue selected."
  exit 0
fi

issue_number="$(printf '%s' "$selection" | cut -f1 | tr -d '#')"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ "${selection_key:-enter}" = "ctrl-y" ]; then
  exec "${script_dir}/handle-issue.bash" --workmux "$issue_number"
fi

exec "${script_dir}/handle-issue.bash" "$issue_number"
