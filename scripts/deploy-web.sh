#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="${REPO_DIR:-$HOME/dev/mybooks}"
REMOTE_HOST="${REMOTE_HOST:-rylee@192.168.12.143}"
REMOTE_DIR="${REMOTE_DIR:-/home/rylee/mybooks-server}"
LEGAL_SRC_DIR="${LEGAL_SRC_DIR:-$REPO_DIR/web/legal}"

cd "$REPO_DIR"

# 1. Verify legal source files exist before building/syncing
for f in privacy.html terms.html; do
  if [[ ! -f "$LEGAL_SRC_DIR/$f" ]]; then
    echo "Missing legal file: $LEGAL_SRC_DIR/$f" >&2
    exit 1
  fi
done

# 2. Analyze & build Flutter web release
flutter pub get
flutter analyze
flutter build web --release

# 3. Copy legal files into build/web/legal so rsync preserves them
mkdir -p build/web/legal
cp -f "$LEGAL_SRC_DIR/privacy.html" "$LEGAL_SRC_DIR/terms.html" build/web/legal/

# 4. Sync to OptiPlex web-dist
rsync -av --delete build/web/ "$REMOTE_HOST:$REMOTE_DIR/web-dist/"

# 5. Recreate container & check nginx config
ssh "$REMOTE_HOST" "cd '$REMOTE_DIR' && \
  test -f web-dist/legal/privacy.html && test -f web-dist/legal/terms.html && \
  docker compose -f docker-compose.web.yml up -d --force-recreate && \
  docker exec mybooks-server-web-1 nginx -t"

echo "Deployed MyBooks web to $REMOTE_HOST:$REMOTE_DIR/web-dist"
