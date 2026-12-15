#!/usr/bin/env bash
#
# create-github-repo.sh — create a GitHub repository, optionally from a local folder.
#
# Uses the GitHub CLI (gh) if it is installed and logged in; otherwise falls back
# to the GitHub REST API with curl and a token in $GITHUB_TOKEN (or $GH_TOKEN).
#
# Usage:
#   ./create-github-repo.sh -n <name> [options]
#
# Options:
#   -n, --name NAME          Repository name (required)
#   -d, --description TEXT   Repository description
#   -o, --org ORG            Create under an organization instead of your account
#       --public             Make it public (default: private)
#   -r, --readme             Initialise the remote with a README
#   -p, --push DIR           Initialise DIR as a git repo (if needed) and push it
#   -h, --help               Show this help
#
# Examples:
#   ./create-github-repo.sh -n my-tool -d "A small tool" --readme
#   ./create-github-repo.sh -n site --public -p ./site
#   GITHUB_TOKEN=xxx ./create-github-repo.sh -n team-repo -o my-org

set -euo pipefail

NAME=""
DESCRIPTION=""
ORG=""
PRIVATE=true
README=false
PUSH_DIR=""

die()  { echo "Error: $*" >&2; exit 1; }
info() { echo "==> $*"; }
usage() { sed -n '3,23p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

# ---- Parse arguments --------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--name)        NAME="${2:-}"; shift 2 ;;
    -d|--description) DESCRIPTION="${2:-}"; shift 2 ;;
    -o|--org)         ORG="${2:-}"; shift 2 ;;
    --public)         PRIVATE=false; shift ;;
    -r|--readme)      README=true; shift ;;
    -p|--push)        PUSH_DIR="${2:-}"; shift 2 ;;
    -h|--help)        usage 0 ;;
    *)                echo "Unknown option: $1" >&2; usage 1 ;;
  esac
done

[[ -n "$NAME" ]] || { echo "Error: --name is required" >&2; usage 1; }
[[ "$NAME" =~ ^[A-Za-z0-9._-]+$ ]] || die "Invalid repo name '$NAME' (use letters, digits, . _ -)"
if [[ -n "$PUSH_DIR" ]]; then
  [[ -d "$PUSH_DIR" ]] || die "Directory '$PUSH_DIR' does not exist"
  $README && die "--readme and --push conflict (the README commit would block the push)"
fi

# ---- Create the repository ---------------------------------------------------
CLONE_URL=""
HTML_URL=""

if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  info "Creating repository with the GitHub CLI"
  endpoint="user/repos"
  [[ -n "$ORG" ]] && endpoint="orgs/$ORG/repos"

  args=(-X POST "$endpoint" -f "name=$NAME" -F "private=$PRIVATE" -F "auto_init=$README")
  [[ -n "$DESCRIPTION" ]] && args+=(-f "description=$DESCRIPTION")

  # One request; gh's built-in --jq extracts both URLs (no separate jq needed).
  urls=$(gh api "${args[@]}" --jq '.clone_url + " " + .html_url') \
    || die "GitHub refused to create the repository"
  read -r CLONE_URL HTML_URL <<<"$urls"
else
  TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
  [[ -n "$TOKEN" ]] || die "Install and log in to gh (gh auth login), or set GITHUB_TOKEN"
  command -v curl >/dev/null 2>&1 || die "curl is required"
  command -v jq   >/dev/null 2>&1 || die "jq is required (for building/parsing JSON)"

  info "Creating repository with the GitHub REST API"
  url="https://api.github.com/user/repos"
  [[ -n "$ORG" ]] && url="https://api.github.com/orgs/$ORG/repos"

  payload=$(jq -n \
    --arg name "$NAME" --arg desc "$DESCRIPTION" \
    --argjson private "$PRIVATE" --argjson init "$README" \
    '{name: $name, description: $desc, private: $private, auto_init: $init}')

  tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
  status=$(curl -sS -o "$tmp" -w '%{http_code}' -X POST "$url" \
    -H "Authorization: Bearer $TOKEN" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    -d "$payload")

  if [[ "$status" != "201" ]]; then
    msg=$(jq -r '.message + (if .errors then ": " + (.errors | map(.message // .code) | join(", ")) else "" end)' "$tmp" 2>/dev/null || cat "$tmp")
    die "GitHub returned HTTP $status — $msg"
  fi
  CLONE_URL=$(jq -r '.clone_url' "$tmp")
  HTML_URL=$(jq -r '.html_url' "$tmp")
fi

info "Created: ${HTML_URL:-$CLONE_URL}"

# ---- Optionally push a local folder -----------------------------------------
if [[ -n "$PUSH_DIR" ]]; then
  info "Pushing '$PUSH_DIR' to $CLONE_URL"
  (
    cd "$PUSH_DIR"
    if [[ ! -d .git ]]; then
      git init -q
      git checkout -q -b main
    fi
    if [[ -z "$(git rev-parse --verify HEAD 2>/dev/null || true)" ]]; then
      git add -A
      git commit -q -m "Initial commit" || die "Nothing to commit in '$PUSH_DIR'"
    fi
    if git remote get-url origin >/dev/null 2>&1; then
      git remote set-url origin "$CLONE_URL"
    else
      git remote add origin "$CLONE_URL"
    fi
    branch=$(git symbolic-ref --short HEAD)
    git push -u origin "$branch"
  )
  info "Pushed."
fi
