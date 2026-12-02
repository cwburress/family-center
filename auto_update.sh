#!/usr/bin/env bash
set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BRANCH="${AUTO_UPDATE_BRANCH:-main}"

cd "$APP_DIR"

git fetch origin "$BRANCH" --quiet
LOCAL_SHA="$(git rev-parse HEAD)"
REMOTE_SHA="$(git rev-parse "origin/$BRANCH")"

if [ "$LOCAL_SHA" = "$REMOTE_SHA" ]; then
  exit 0
fi

echo "[auto_update] Updating $BRANCH: $LOCAL_SHA -> $REMOTE_SHA"
git pull --ff-only origin "$BRANCH"

if [ -f "$APP_DIR/requirements.txt" ] && git diff --name-only "$LOCAL_SHA" "$REMOTE_SHA" | grep -qx "requirements.txt"; then
  "$APP_DIR/venv/bin/pip" install --quiet -r "$APP_DIR/requirements.txt"
fi

if [ -x "$APP_DIR/restart.sh" ]; then
  "$APP_DIR/restart.sh"
elif command -v systemctl >/dev/null 2>&1; then
  sudo -n systemctl restart familycenter 2>/dev/null || true
fi

echo "[auto_update] Update complete."
