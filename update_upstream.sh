#!/bin/bash
set -euo pipefail

# =============================================================================
# ChatTwo Upstream Sync Script
# Author: Claude Code
# Description: Sync upstream Infiziert90/ChatTwo to local fork (repo-root mode)
#              适配到工作区新路径：直接在仓库内开发，不再拷贝到单独 WORK_DIR
# =============================================================================

# ---- Configuration ----
# 仓库根目录 = 脚本自身所在目录（搬移后无需改路径）
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UPSTREAM_OWNER="Infiziert90"
UPSTREAM_REPO="ChatTwo"
UPSTREAM_BRANCH="main"
LOCAL_MAIN="main"
LOCAL_PATCH="cn-patch"
API_BASE="https://api.github.com/repos/${UPSTREAM_OWNER}/${UPSTREAM_REPO}"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

info()  { echo -e "${BLUE}[INFO]${NC} $*"; }
ok()    { echo -e "${GREEN}[OK]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
err()   { echo -e "${RED}[ERR]${NC} $*"; }

# ---- Check dependencies ----
command -v curl >/dev/null 2>&1 || { err "curl is required but not installed."; exit 1; }
command -v tar >/dev/null 2>&1 || { err "tar is required but not installed."; exit 1; }

PYTHON_EXE=""
for py in python3 python py /c/Python314/python; do
    if command -v "$py" >/dev/null 2>&1; then
        PYTHON_EXE="$py"
        break
    fi
done
if [[ -z "$PYTHON_EXE" ]]; then
    err "Python is required but not found."
    exit 1
fi
ok "Using Python: $PYTHON_EXE"
ok "Repo dir: $REPO_DIR"

# ---- Get SHAs ----
cd "$REPO_DIR"
LOCAL_MAIN_SHA=$(git rev-parse "$LOCAL_MAIN")
info "Local $LOCAL_MAIN: ${LOCAL_MAIN_SHA:0:7}"

info "Fetching upstream $UPSTREAM_BRANCH SHA via GitHub API..."
UPSTREAM_SHA=$(curl -s --connect-timeout 15 "${API_BASE}/git/refs/heads/${UPSTREAM_BRANCH}" | "$PYTHON_EXE" -c "import json,sys; print(json.load(sys.stdin)['object']['sha'])")
info "Upstream $UPSTREAM_BRANCH: ${UPSTREAM_SHA:0:7}"

# Use recorded upstream SHA for comparison since local sync commits are not in upstream repo
LAST_UPSTREAM_SHA=""
if [[ -f ".last-upstream-sha" ]]; then
    LAST_UPSTREAM_SHA=$(cat ".last-upstream-sha")
    info "Last synced upstream SHA: ${LAST_UPSTREAM_SHA:0:7}"
fi

COMPARE_SHA="${LAST_UPSTREAM_SHA:-$LOCAL_MAIN_SHA}"

if [[ "$COMPARE_SHA" == "$UPSTREAM_SHA" ]]; then
    ok "Already up to date with upstream."
    exit 0
fi

# ---- Check commits behind ----
info "Checking commit history..."
COMMITS_JSON=$(curl -s --connect-timeout 15 "${API_BASE}/commits?sha=${UPSTREAM_SHA}&per_page=30")
echo "$COMMITS_JSON" | "$PYTHON_EXE" -c "
import json, sys
commits = json.load(sys.stdin)
last_sha = '${COMPARE_SHA}'
count = 0
for c in commits:
    if c['sha'].startswith(last_sha):
        break
    count += 1
    msg = c['commit']['message'].split('\n')[0]
    print(f'  {c[\"sha\"][:7]} {msg}')
if count == 0:
    print('  (could not determine exact delta; upstream may have diverged)')
else:
    print(f'\nBehind by ~{count} commit(s).')
"

read -rp "Continue with sync? [Y/n] " confirm
if [[ "$confirm" =~ ^[Nn]$ ]]; then
    warn "Aborted by user."
    exit 0
fi

# ---- Download tarball ----
TMP_DIR=$(mktemp -d)
trap "rm -rf '$TMP_DIR'" EXIT

TARBALL="${TMP_DIR}/upstream.tar.gz"
info "Downloading upstream tarball..."
curl -L --connect-timeout 30 -o "$TARBALL" "${API_BASE}/tarball/${UPSTREAM_SHA}"
ok "Downloaded to $TARBALL"

# ---- Extract ----
info "Extracting tarball..."
tar -xzf "$TARBALL" -C "$TMP_DIR"
UPSTREAM_DIR=$(find "$TMP_DIR" -maxdepth 1 -type d | tail -n +2 | head -n 1)
ok "Extracted to $UPSTREAM_DIR"

# ---- Import to git ----
cd "$REPO_DIR"
info "Creating sync branch..."

# Stash any local changes just in case
if ! git diff --quiet HEAD; then
    warn "Working tree is dirty, stashing changes..."
    git stash push -m "auto-stash-before-upstream-sync"
fi

git checkout "$LOCAL_MAIN"
git branch -D upstream-sync 2>/dev/null || true
git checkout -b upstream-sync

info "Copying upstream files..."
cp -r "${UPSTREAM_DIR}"/* .

# Stage only files that actually changed content
git add -A

# Check if there is anything to commit
if git diff --cached --quiet; then
    ok "No actual content changes detected (only timestamps differ). Already up to date."
    git checkout "$LOCAL_PATCH"
    git branch -D upstream-sync 2>/dev/null || true
    exit 0
fi

git commit -m "Sync with upstream ${UPSTREAM_OWNER}/${UPSTREAM_REPO} ${UPSTREAM_BRANCH} (${UPSTREAM_SHA:0:7})

Co-Authored-By: Claude Code <noreply@anthropic.com>"
ok "Committed upstream sync"

# ---- Merge to main ----
git checkout "$LOCAL_MAIN"
git merge upstream-sync --ff-only
ok "Fast-forwarded $LOCAL_MAIN"

# ---- Merge to cn-patch ----
git checkout "$LOCAL_PATCH"
info "Merging $LOCAL_MAIN into $LOCAL_PATCH..."
if git merge "$LOCAL_MAIN" -m "Merge upstream ${UPSTREAM_BRANCH} into ${LOCAL_PATCH}

Co-Authored-By: Claude Code <noreply@anthropic.com>"; then
    ok "Merged successfully with no conflicts."
else
    err "Merge conflicts detected! Please resolve them manually."
    err "After resolving, run: git add -A && git commit && git checkout $LOCAL_PATCH"
    exit 1
fi

# ---- Analyze Chinese changes ----
info "Analyzing Chinese (zh-Hans / zh-Hant) changes..."
echo ""
echo "========================================"
echo "  Chinese Language File Changes"
echo "========================================"

ZH_FILES=("ChatTwo/Resources/Language.zh-Hans.resx" "ChatTwo/Resources/Language.zh-Hant.resx")
HAS_ZH_CHANGES=false

for f in "${ZH_FILES[@]}"; do
    if git diff "${LOCAL_MAIN}..HEAD" -- "$f" | grep -q '^[-+]'; then
        HAS_ZH_CHANGES=true
        echo ""
        echo "File: $f"
        echo "----------------------------------------"
        git diff "${LOCAL_MAIN}..HEAD" -- "$f" | grep -E '^[\+\-].*' | grep -v '^[\+\-][\+\-][\+\-]' | head -40
    fi
done

if [[ "$HAS_ZH_CHANGES" == false ]]; then
    echo "No changes in Chinese language files since last upstream sync."
fi

echo ""
echo "========================================"

# ---- Record upstream SHA ----
echo "$UPSTREAM_SHA" > ".last-upstream-sha"
ok "Recorded upstream SHA for next sync"

# ---- Cleanup ----
git branch -D upstream-sync 2>/dev/null || true
ok "Cleaned up temporary branch"

echo ""
echo "========================================"
echo "  Sync Complete!"
echo "========================================"
echo "Upstream: ${UPSTREAM_SHA:0:7}"
echo "Local main: $(git rev-parse "$LOCAL_MAIN" | cut -c1-7)"
echo "Local $LOCAL_PATCH: $(git rev-parse "$LOCAL_PATCH" | cut -c1-7)"
echo "Working tree is the repo itself: $REPO_DIR"
echo "========================================"
