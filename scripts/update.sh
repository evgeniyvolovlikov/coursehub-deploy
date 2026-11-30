#!/usr/bin/env bash
# Обновление прода до свежего main всех трёх репозиториев:
#   bash scripts/update.sh
# Порядок: pull → сборка образов (сайт пока работает на старых) → бэкап → миграции →
# перезапуск → smoke. Упало до миграций — прод не тронут; после — см. «Откат» в FIRST-DEPLOY.md.
set -euo pipefail

cd "$(dirname "$0")/.."
DEPLOY_DIR="$(pwd)"
set -a; . ./.env; set +a
BACKEND_DIR="${BACKEND_DIR:-../coursehub-backend}"
FRONTEND_DIR="${FRONTEND_DIR:-../coursehub-frontend}"

echo "1/6 git pull"
for dir in "$DEPLOY_DIR" "$BACKEND_DIR" "$FRONTEND_DIR"; do
	git -C "$dir" pull --ff-only
	echo "   $(basename "$(cd "$dir" && pwd)"): $(git -C "$dir" log -1 --format='%h %s')"
done

echo "2/6 сборка образов"
# --profile tools: иначе образ migrate не пересобирается, и шаг 4 применил бы
# миграции из старого кода — новые таблицы не появились бы
docker compose --profile tools build

echo "3/6 бэкап базы"
bash scripts/backup.sh

echo "4/6 миграции"
docker compose --profile tools run --rm migrate

echo "5/6 перезапуск"
docker compose up -d
docker image prune -f > /dev/null

echo "6/6 проверка"
sleep 10
bash scripts/smoke.sh "https://$DOMAIN"
