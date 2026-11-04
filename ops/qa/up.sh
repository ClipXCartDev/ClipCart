#!/usr/bin/env bash
# Bring up the local QA stack and seed admin / editor / customer accounts.
#
#   bash ops/qa/up.sh            # password Qa2026local unless QA_PASSWORD is set
#   docker compose -f ops/qa/docker-compose.yml down -v   # throw it all away
#
# Then point a QA build of the app at it (installs beside the real app):
#   flutter build apk --release -Pqa=true --target-platform android-x64 \
#     --dart-define=API_BASE_URL=http://localhost:8099/api/v1 \
#     --dart-define=CONFIG_URL=http://127.0.0.1:9/none.json
#   adb reverse tcp:8099 tcp:8099
#
# The password is alphanumeric on purpose: `adb shell input text` cannot type
# most symbols.
set -euo pipefail
cd "$(dirname "$0")"

if [ ! -f .env ]; then
  "$(command -v python || command -v python3)" - <<'EOF'
import secrets
open(".env", "w").write(f"""ENV=dev
POSTGRES_USER=clipcart
POSTGRES_PASSWORD={secrets.token_urlsafe(16)}
POSTGRES_DB=clipcart
JWT_SECRET={secrets.token_urlsafe(32)}
STORAGE_PROVIDER=local
STORAGE_DIR=/app/storage
STORAGE_URL_SECRET={secrets.token_urlsafe(32)}
CORS_ORIGINS=*
""")
EOF
fi

docker compose up -d --build
for _ in $(seq 1 30); do
  curl -fsS http://127.0.0.1:8099/health >/dev/null 2>&1 && break
  sleep 2
done
docker compose exec -T -e SEED_PASSWORD="${QA_PASSWORD:-Qa2026local}" api python scripts/seed.py
echo "API: http://127.0.0.1:8099/api/v1"
