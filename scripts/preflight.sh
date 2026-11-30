#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════════
#  Предрелизная проверка coursehub: оба репозитория + конфиг деплоя, одной командой.
#
#    cd coursehub-deploy && bash scripts/preflight.sh
#
#  Нужно: Node 24, pnpm, npm, Docker. Запускается локально, ничего не
#  деплоит: миграции и seed проверяются на отдельных временных PostgreSQL и Redis
#  (только loopback, порты 55439 и 56389). Контейнеры удаляются в конце.
#  Флаги: --fast — без docker build образов (быстрее, но образы не проверены).
# ═══════════════════════════════════════════════════════════════════════════════
set -uo pipefail

DEPLOY_DIR="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
resolve_repo() {
	local dir="$1"
	case "$dir" in /*) ;; *) dir="$DEPLOY_DIR/$dir" ;; esac
	(cd "$dir" && pwd)
}
BACKEND_DIR="$(resolve_repo "${BACKEND_DIR:-../coursehub-backend}")" || exit 1
FRONTEND_DIR="$(resolve_repo "${FRONTEND_DIR:-../coursehub-frontend}")" || exit 1
# Сборка образов только из отслеживаемых файлов HEAD: локальный контент и .env
# приватного проекта не могут попасть в контекст Docker.
for repo in "$BACKEND_DIR" "$FRONTEND_DIR" "$DEPLOY_DIR"; do
	git -C "$repo" diff --quiet HEAD -- || {
		echo "Сначала сохраните или уберите незакоммиченные правки: $repo" >&2
		exit 1
	}
done
FAST=0; [ "${1:-}" = "--fast" ] && FAST=1

PG_NAME="coursehub-preflight-pg-$$"
REDIS_NAME="coursehub-preflight-redis-$$"
PG_PORT=55439
REDIS_PORT=56389
PG_URL="postgresql://preflight:preflight@127.0.0.1:${PG_PORT}/preflight"
REDIS_URL="redis://127.0.0.1:${REDIS_PORT}"
PG_ID=''
REDIS_ID=''
SEED_DIR="$(mktemp -d)" || exit 1
BUILD_DIR="$SEED_DIR/build"
mkdir -p "$BUILD_DIR" || exit 1
LOG_DIR="$DEPLOY_DIR/.preflight-logs"
mkdir -p "$LOG_DIR" || exit 1

declare -a RESULTS=()
FAILED=0

# step "название" команда… — вывод в лог, в консоль только итог
step() {
	local title="$1"; shift
	local log="$LOG_DIR/$(echo "$title" | tr ' /:' '___').log"
	printf '  … %s' "$title"
	if "$@" >"$log" 2>&1; then
		printf '\r  ✓ %s\n' "$title"; RESULTS+=("✓ $title")
	else
		printf '\r  ✗ %s  (лог: %s)\n' "$title" "$log"; RESULTS+=("✗ $title — $log"); FAILED=1
	fi
}

# check "название" условие — без лога, для быстрых проверок файлов
check() {
	local title="$1"; shift
	if "$@" >/dev/null 2>&1; then printf '  ✓ %s\n' "$title"; RESULTS+=("✓ $title")
	else printf '  ✗ %s\n' "$title"; RESULTS+=("✗ $title"); FAILED=1; fi
}

cleanup_services() {
	if [ -n "$PG_ID" ]; then docker rm -fv "$PG_ID" >/dev/null 2>&1 || true; PG_ID=''; fi
	if [ -n "$REDIS_ID" ]; then docker rm -fv "$REDIS_ID" >/dev/null 2>&1 || true; REDIS_ID=''; fi
}
cleanup() {
	cleanup_services
	rm -rf -- "$SEED_DIR"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# AppModule в test читает .env из cwd. Запускаем seed из пустой временной папки,
# с явным окружением и без доступа к рабочим настройкам почты, Redis или Sentry.
run_isolated_seed() (
	local entry="$1"; shift
	cd "$SEED_DIR" || exit 1
	env -i PATH="$PATH" HOME="$HOME" NODE_ENV=test \
		DATABASE_URL="$PG_URL" REDIS_URL="$REDIS_URL" CLIENT_URL=http://localhost:4000 \
		JWT_SECRET=preflight-not-for-production-0123456789 \
		YANDEX_CLIENT_ID=preflight-id YANDEX_CLIENT_SECRET=preflight-secret \
		YANDEX_CALLBACK_URL=http://localhost:3000/api/auth/yandex/callback \
		SEED_COURSE_SLUG=regression-course LOG_LEVEL=warn node "$BACKEND_DIR/dist/src/$entry" "$@"
)

export BACKEND_DIR FRONTEND_DIR
# Шрифты доступны seed, но конфигурация и исходные тексты из репозитория не подгружаются.
ln -s "$BACKEND_DIR/assets" "$SEED_DIR/assets" || exit 1

export_snapshot() {
	local repo="$1" destination="$2"
	mkdir -p "$destination" && git -C "$repo" archive HEAD | tar -xf - -C "$destination"
}

echo "coursehub preflight"
echo "  бэкенд:   $BACKEND_DIR"
echo "  фронтенд: $FRONTEND_DIR"
echo

# ─── 1. Файлы, без которых прод не соберётся ─────────────────────────────────
echo "1. Структура репозиториев"
check "шрифты OG в coursehub-backend/assets/fonts (их копирует Dockerfile)" \
	test -f "$BACKEND_DIR/assets/fonts/Inter-Regular.otf" -a -f "$BACKEND_DIR/assets/fonts/Inter-Bold.otf" -a -f "$BACKEND_DIR/assets/fonts/Inter-SemiBold.otf"
check "prisma/migrations/migration_lock.toml" test -f "$BACKEND_DIR/prisma/migrations/migration_lock.toml"
check "pnpm-lock.yaml бэкенда" test -f "$BACKEND_DIR/pnpm-lock.yaml"
check "package-lock.json фронтенда" test -f "$FRONTEND_DIR/package-lock.json"
check ".dockerignore фронтенда (без него node_modules с хоста ломают сборку образа)" \
	grep -qx 'node_modules' "$FRONTEND_DIR/.dockerignore"
check ".env не попадает в git (бэкенд)" bash -c '! git -C "$1" ls-files --error-unmatch .env' _ "$BACKEND_DIR"
check ".env не попадает в git (фронтенд)" bash -c '! git -C "$1" ls-files --error-unmatch .env' _ "$FRONTEND_DIR"
check "нет черновой страницы src/pages/angular-page" test ! -e "$FRONTEND_DIR/src/pages/angular-page"
echo

# ─── 2. Бэкенд ────────────────────────────────────────────────────────────────
echo "2. Бэкенд"
cd "$BACKEND_DIR" || exit 1
step "backend: pnpm install --frozen-lockfile" pnpm install --frozen-lockfile
step "backend: prisma generate" env DATABASE_URL="$PG_URL" pnpm prisma generate
step "backend: типы + линтер + формат (pnpm validate)" pnpm validate
step "backend: тесты (pnpm test)" pnpm test
step "backend: сборка (pnpm build)" pnpm build

# Миграции на чистой базе: порядок и SQL, затем сверка схемы с результатом
if PG_ID="$(docker run -d --name "$PG_NAME" -p "127.0.0.1:$PG_PORT:5432" \
	-e POSTGRES_USER=preflight -e POSTGRES_PASSWORD=preflight -e POSTGRES_DB=preflight \
	postgres:16-alpine)" &&
	REDIS_ID="$(docker run -d --name "$REDIS_NAME" -p "127.0.0.1:$REDIS_PORT:6379" redis:7-alpine)"; then
	for _ in $(seq 1 30); do
		if docker exec "$PG_ID" pg_isready -h 127.0.0.1 -U preflight -d preflight >/dev/null 2>&1 &&
			docker exec "$REDIS_ID" redis-cli ping >/dev/null 2>&1; then break; fi
		sleep 1
	done
	if docker exec "$PG_ID" pg_isready -h 127.0.0.1 -U preflight -d preflight >/dev/null 2>&1 &&
		docker exec "$REDIS_ID" redis-cli ping >/dev/null 2>&1; then
		step "backend: все миграции на пустой базе (migrate deploy)" env DATABASE_URL="$PG_URL" pnpm prisma migrate deploy
		# Миграции должны попасть именно во временную базу. Если prisma.config.ts грузит .env
		# с override, DATABASE_URL подменяется локальным — и migrate/diff проверяют НЕ ту базу
		check "backend: миграции применены именно к временной базе (prisma.config.ts не подменяет DATABASE_URL)" \
			bash -c "[ \"\$(docker exec $PG_ID psql -U preflight -d preflight -tAc \"select to_regclass('public.users')\")\" = users ]"
		# Prisma 7: сравнить базу после миграций со schema.prisma; --exit-code: 2 = есть расхождения
		step "backend: schema.prisma совпадает с миграциями (migrate diff)" \
			env DATABASE_URL="$PG_URL" pnpm prisma migrate diff --from-config-datasource --to-schema prisma/schema.prisma --exit-code
		step "backend: регрессионный seed" run_isolated_seed seed.js
		step "backend: сверка синтетического силлабуса" run_isolated_seed seed.js --check
		step "backend: template seed на чистой базе" run_isolated_seed demo-seed.js
		step "backend: template seed (повторный запуск)" run_isolated_seed demo-seed.js
	else
		RESULTS+=("✗ временные PostgreSQL/Redis не готовы"); FAILED=1
	fi
else
	RESULTS+=("✗ временные PostgreSQL/Redis не запустились (Docker и порты 55439/56389)"); FAILED=1
fi
cleanup_services
if [ $FAST -eq 0 ]; then
	step "backend: экспорт HEAD для Docker" export_snapshot "$BACKEND_DIR" "$BUILD_DIR/backend"
	step "backend: docker build (production)" docker build --target production -t coursehub-backend:preflight "$BUILD_DIR/backend"
	step "backend: docker build (migrate)" docker build --target migrate -t coursehub-backend-migrate:preflight "$BUILD_DIR/backend"
	step "backend: в образе есть шрифты и Prisma Client" \
		docker run --rm --entrypoint sh coursehub-backend:preflight -c 'test -f assets/fonts/Inter-Regular.otf && test -d node_modules/.prisma/client'
fi
echo

# ─── 3. Фронтенд ──────────────────────────────────────────────────────────────
echo "3. Фронтенд"
cd "$FRONTEND_DIR" || exit 1
step "frontend: npm ci" npm ci
step "frontend: типы (npm run typecheck)" npm run typecheck
step "frontend: формат (npm run format:check)" npm run format:check
step "frontend: линтеры (npm run lint)" npm run lint
step "frontend: тесты (npm run test:run)" npm run test:run
step "frontend: production-сборка с бюджетами" npm run build:prod
step "frontend: demo-сборка и проверка артефакта" npm run build:demo
step "frontend: установка Chromium" npx playwright install chromium
step "frontend: demo E2E" npm run e2e:demo
if [ $FAST -eq 0 ]; then
	step "frontend: экспорт HEAD для Docker" export_snapshot "$FRONTEND_DIR" "$BUILD_DIR/frontend"
	step "frontend: docker build (Dockerfile.ssr)" docker build -f "$BUILD_DIR/frontend/Dockerfile.ssr" -t coursehub-frontend:preflight "$BUILD_DIR/frontend"
fi
echo

# ─── 4. Конфиг деплоя ─────────────────────────────────────────────────────────
echo "4. Деплой"
cd "$DEPLOY_DIR" || exit 1
# Подставные значения: проверяется синтаксис и что все ${…:?} заданы, а не ваши секреты
step "deploy: docker compose config" env DOMAIN=example.com POSTGRES_PASSWORD=x REDIS_PASSWORD=x JWT_SECRET=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx \
	YANDEX_CLIENT_ID=x YANDEX_CLIENT_SECRET=x \
	docker compose --env-file /dev/null -f docker-compose.yml config -q
step "deploy: docker compose config (journald)" env DOMAIN=example.com POSTGRES_PASSWORD=x REDIS_PASSWORD=x JWT_SECRET=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx \
	YANDEX_CLIENT_ID=x YANDEX_CLIENT_SECRET=x \
	docker compose --env-file /dev/null -f docker-compose.yml -f logging.journald.yml config -q
if [ "${CHECK_DEPLOY_ENV:-0}" = 1 ]; then
	check "deploy/.env: существует" test -f .env
	check "deploy/.env: отдельный проект coursehub" grep -qx "COMPOSE_PROJECT_NAME=coursehub" .env
	check "deploy/.env: REDIS_PASSWORD задан" grep -Eq '^REDIS_PASSWORD=[a-f0-9]{24,}$' .env
	check "deploy/.env: DOMAIN без https:// и /" bash -c "grep -Eq '^DOMAIN=[a-z0-9.-]+$' .env"
	check "deploy/.env: JWT_SECRET ≥ 32 символов" bash -c "grep -Eq '^JWT_SECRET=.{32,}$' .env"
	check "deploy/.env: POSTGRES_PASSWORD задан" bash -c "grep -Eq '^POSTGRES_PASSWORD=.{12,}$' .env"
	check "deploy/.env: Яндекс ID задан" bash -c "grep -Eq '^YANDEX_CLIENT_ID=.+$' .env && grep -Eq '^YANDEX_CLIENT_SECRET=.+$' .env"
	check "deploy/.env: PREVIEW_MODE — on или off" bash -c "! grep -Eq '^PREVIEW_MODE=' .env || grep -Eq '^PREVIEW_MODE=(on|off)$' .env"
	# Пустой или короткий токен при on открыл бы сайт любому (?preview= с пустым значением)
	check "deploy/.env: при PREVIEW_MODE=on PREVIEW_TOKEN — ≥ 16 символов [a-z0-9]" \
		bash -c "! grep -Eq '^PREVIEW_MODE=on$' .env || grep -Eq '^PREVIEW_TOKEN=[a-z0-9]{16,}$' .env"
	check "deploy/.env: нет GitHub/Google (149-ФЗ, бэкенд не стартует)" bash -c "! grep -Eq '^(GITHUB|GOOGLE)_CLIENT_ID=.+$' .env"
fi
echo

echo "═══ Итог ═══"
printf '%s\n' "${RESULTS[@]}"
if [ $FAILED -eq 0 ]; then echo; echo "Всё зелёное — можно переходить к smoke.sh на стенде."; exit 0; fi
echo; echo "Есть красные пункты — подробности в логах $LOG_DIR"; exit 1
