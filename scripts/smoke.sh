#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════════
#  Смоук-тест живого стенда coursehub: Caddy → SSR + API, как увидят пользователи.
#
#    bash scripts/smoke.sh https://example.com      # замените на домен своего сайта
#    bash scripts/smoke.sh https://localhost        # локальный стенд coursehub-deploy
#                                                   # (DOMAIN=localhost, сертификат Caddy
#                                                   #  самоподписанный — проверка TLS выключается)
#  Только чтение: ничего не создаёт и не меняет. Нужны curl и grep.
# ═══════════════════════════════════════════════════════════════════════════════
set -uo pipefail

BASE="${1:-https://localhost}"; BASE="${BASE%/}"
CURL=(curl -sS --max-time 20)
case "$BASE" in *localhost*|*127.0.0.1*) CURL+=(-k) ;; esac
# Закрытый режим (PREVIEW_MODE=on): без cookie все адреса отдают заглушку.
# Токен берётся из окружения, а если его нет — из .env рядом (при PREVIEW_MODE=on):
# иначе на сервере в закрытом режиме все проверки получили бы заглушку
ENV_FILE="$(dirname "$0")/../.env"
# При прямом запуске smoke читаем только значение слага, не исполняя .env.
if [ -z "${COURSE_SLUG:-}" ] && [ -r "$ENV_FILE" ]; then
	COURSE_SLUG="$(grep -E '^COURSE_SLUG=[a-z0-9]+(-[a-z0-9]+)*$' "$ENV_FILE" | tail -1 | cut -d= -f2-)"
fi
COURSE="${COURSE_SLUG:-demo-project-management}"
if [ -z "${PREVIEW_TOKEN:-}" ] && [ -r "$ENV_FILE" ] && grep -Eq '^PREVIEW_MODE=on$' "$ENV_FILE"; then
	PREVIEW_TOKEN="$(grep -E '^PREVIEW_TOKEN=' "$ENV_FILE" | tail -1 | cut -d= -f2-)"
fi
[ -n "${PREVIEW_TOKEN:-}" ] && CURL+=(-H "Cookie: coursehub_preview=$PREVIEW_TOKEN")

PASS=0; FAIL=0; WARN=0
ok()   { printf '  ✓ %s\n' "$1"; PASS=$((PASS + 1)); }
bad()  { printf '  ✗ %s\n' "$1"; FAIL=$((FAIL + 1)); }
warn() { printf '  ! %s\n' "$1"; WARN=$((WARN + 1)); }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# fetch путь [доп. аргументы curl] → $TMP/body, $TMP/headers, переменная CODE
fetch() {
	local path="$1"; shift
	CODE=$("${CURL[@]}" -o "$TMP/body" -D "$TMP/headers" -w '%{http_code}' "$@" "$BASE$path" 2>"$TMP/err") || CODE=000
}
header() { grep -is "^$1:" "$TMP/headers" | head -1 | cut -d' ' -f2- | tr -d '\r'; }
body_has() { grep -qs -- "$1" "$TMP/body"; }

echo "Смоук-тест: $BASE"
echo

# Стенд вообще отвечает? Иначе все проверки ниже — 000 и ничего не говорят
fetch /
if [ "$CODE" = 000 ]; then
	echo "  ✗ $BASE не отвечает: $(tr -d '\n' < "$TMP/err" | cut -c1-160)"
	echo
	echo "  Стенд не запущен или недоступен. Локально:"
	echo "    cd coursehub-deploy && docker compose ps        # все сервисы должны быть Up"
	echo "    docker compose logs --tail=50 caddy backend frontend"
	echo "  Запуск стенда — RELEASE-CHECKLIST.md, раздел B."
	exit 1
fi

echo "API"
fetch /api/health;       [ "$CODE" = 200 ] && ok "/api/health → 200" || bad "/api/health → $CODE"
fetch /api/health/ready; [ "$CODE" = 200 ] && ok "/api/health/ready → 200 (БД и Redis)" || bad "/api/health/ready → $CODE"
fetch /api/does-not-exist; [ "$CODE" = 404 ] && ok "неизвестный /api → 404, а не страница SSR" || bad "неизвестный /api → $CODE"
# Курс-черновик (до публикации) — не ошибка: проверки страницы курса пропускаются.
# REQUIRE_COURSE=1 — требовать опубликованный курс (после запуска курса)
DRAFT=0
fetch "/api/courses/$COURSE"
if [ "$CODE" = 200 ]; then
	ok "курс $COURSE отдаётся API"
elif [ "$CODE" = 404 ] && [ "${REQUIRE_COURSE:-0}" != 1 ]; then
	DRAFT=1
	warn "курс $COURSE не опубликован (черновик или ещё не создан) — проверки страницы курса пропущены"
else
	bad "/api/courses/$COURSE → $CODE (проверьте COURSE_SLUG и публикацию курса)"
fi
fetch /api/certificates/AAAA-AAAA-AAAA; [ "$CODE" = 404 ] && ok "несуществующий сертификат → 404" || bad "проверка сертификата → $CODE"
fetch /api/newsletter/subscribe -X POST -H 'Content-Type: application/json' --data '{"email":"bad","consent":true}'
# Рассылка на старте выключена (NEWSLETTER_ENABLED=false) — эндпоинтов нет вовсе
if [ "${NEWSLETTER_ENABLED:-false}" = true ]; then
	[ "$CODE" = 400 ] && ok "подписка с кривым email → 400" || bad "подписка с кривым email → $CODE"
else
	[ "$CODE" = 404 ] && ok "рассылка выключена: /api/newsletter → 404" || bad "рассылка должна быть выключена, а /api/newsletter/subscribe → $CODE"
fi
fetch /api/analytics/summary; [ "$CODE" = 401 ] && ok "админ-эндпоинт без входа → 401" || bad "/api/analytics/summary без входа → $CODE"
# Выключенные на старте функции: эндпоинтов нет вовсе (404), а не «нужен вход» (401)
fetch /api/support/tickets/me
if [ "${SUPPORT_ENABLED:-false}" = true ]; then
	[ "$CODE" = 401 ] && ok "обращения в поддержку без входа → 401" || bad "/api/support/tickets/me без входа → $CODE"
else
	[ "$CODE" = 404 ] && ok "поддержка выключена: /api/support → 404" || bad "поддержка должна быть выключена, а /api/support/tickets/me → $CODE"
fi
# expect_disabled ФЛАГ путь подпись — пропускается, если в окружении ФЛАГ=true
expect_disabled() {
	[ "$(printenv "$1" || true)" = true ] && return
	fetch "$2"
	[ "$CODE" = 404 ] && ok "$3 выключены: $2 → 404" || bad "$3 должны быть выключены, а $2 → $CODE"
}
expect_disabled COMMENTS_ENABLED /api/notifications/unread-count "комментарии"
# Отзывы включены по умолчанию (REVIEWS_ENABLED=true в .env.example): выключенными их
# проверяем только при явном REVIEWS_ENABLED=false
if [ "$(printenv REVIEWS_ENABLED || true)" = false ]; then
	fetch "/api/courses/$COURSE/reviews/summary"
	[ "$CODE" = 404 ] && ok "отзывы выключены: сводка → 404" || bad "отзывы должны быть выключены, а сводка → $CODE"
elif [ $DRAFT -eq 0 ]; then
	fetch "/api/courses/$COURSE/reviews/summary"
	[ "$CODE" = 200 ] && ok "отзывы включены: сводка → 200" || bad "отзывы включены, а сводка → $CODE"
fi
expect_disabled PUBLIC_PROFILE_ENABLED /api/profile/smoke-test-user "публичные профили"
# Вход только с согласием на обработку ПДн: без ?consent= — возврат на сайт с ошибкой, а не к Яндексу
fetch /api/auth/yandex
if [ "$CODE" = 302 ] && header location | grep -q 'error=auth_failed'; then
	ok "вход без согласия на обработку ПДн не начинается"
else
	bad "/api/auth/yandex без ?consent= → $CODE $(header location) (ожидался редирект с error=auth_failed)"
fi
fetch /api/auth/providers
if [ "$CODE" = 200 ] && body_has '"yandex"'; then
	ok "способы входа: $(grep -o '"providers":\[[^]]*\]' "$TMP/body" | sed 's/"providers"://')"
	if body_has '"github"' || body_has '"google"'; then
		bad "включён иностранный вход (GitHub/Google) — запрещено 149-ФЗ с 07.07.2026"
	fi
else
	bad "/api/auth/providers → $CODE (нужен Яндекс ID: YANDEX_CLIENT_ID)"
fi
fetch /api/health; [ -z "$(header x-powered-by)" ] && ok "нет X-Powered-By" || bad "X-Powered-By: $(header x-powered-by)"

echo
echo "CORS"
fetch /api/articles/navigation-tree -X OPTIONS -H "Origin: $BASE" -H 'Access-Control-Request-Method: GET'
[ "$(header access-control-allow-origin)" = "$BASE" ] && ok "свой origin разрешён" || bad "Access-Control-Allow-Origin для $BASE: «$(header access-control-allow-origin)» (CLIENT_URL?)"
fetch /api/articles/navigation-tree -X OPTIONS -H 'Origin: https://evil.example' -H 'Access-Control-Request-Method: GET'
[ "$(header access-control-allow-origin)" != "https://evil.example" ] && ok "чужой origin не разрешён" || bad "CORS разрешает https://evil.example"
# CSRF: изменяющий запрос с чужого сайта бэкенд отклоняет до проверки сессии
fetch /api/auth/logout -X POST -H 'Origin: https://evil.example'
[ "$CODE" = 403 ] && ok "POST с чужого Origin → 403" || bad "POST /api/auth/logout с чужого Origin → $CODE (ожидался 403)"

echo
echo "Заголовки страниц"
fetch /
case "$(header content-security-policy)$(header content-security-policy-report-only)" in
	*"object-src 'none'"*) ok "CSP есть" ;;
	*) bad "у страницы нет Content-Security-Policy (Caddyfile, CSP_HEADER)" ;;
esac
[ -n "$(header strict-transport-security)" ] && ok "HSTS есть" || bad "нет Strict-Transport-Security"

echo
echo "SSR и SEO"
fetch /
[ "$CODE" = 200 ] && ok "главная → 200" || bad "главная → $CODE"
body_has 'ng-server-context' && ok "главная отрендерена на сервере (SSR)" || bad "главная без ng-server-context — SSR не сработал"
body_has 'property="og:title"' && ok "главная: og:title" || bad "главная: нет og:title"
CANONICAL=$(grep -o '<link[^>]*rel="canonical"[^>]*>' "$TMP/body" | head -1)
if printf '%s' "$CANONICAL" | grep -Fq -e "href=\"$BASE\"" -e "href=\"$BASE/\""; then
	ok "главная: canonical своего домена"
else
	bad "главная: canonical не совпадает с $BASE (проверьте SITE_URL при сборке)"
fi
if [ $DRAFT -eq 0 ]; then
	fetch "/courses/$COURSE"
	[ "$CODE" = 200 ] && ok "страница курса → 200" || bad "страница курса → $CODE"
	body_has 'application/ld+json' && body_has '"Course"' && ok "курс: JSON-LD Course" || bad "курс: нет JSON-LD Course"
	body_has 'og:image' && ok "курс: og:image" || bad "курс: нет og:image"
	OG=$(grep -o 'property="og:image" content="[^"]*"' "$TMP/body" | head -1 | sed 's/.*content="//;s/"$//')
	case "$OG" in "$BASE"/*) ok "og:image — абсолютный адрес своего домена" ;; "") ;; *) bad "og:image ведёт не на $BASE: $OG" ;; esac
fi
fetch /robots.txt
[ "$CODE" = 200 ] && body_has "Sitemap: $BASE/sitemap.xml" && ok "robots.txt со ссылкой на sitemap" || bad "robots.txt → $CODE или без «Sitemap: $BASE/sitemap.xml»"
fetch /sitemap.xml
if [ $DRAFT -eq 0 ]; then
	[ "$CODE" = 200 ] && body_has '<urlset' && body_has "$BASE/courses/$COURSE" && ok "sitemap.xml с курсом" || bad "sitemap.xml → $CODE или без курса"
	fetch "/api/og/courses/$COURSE"
	[ "$CODE" = 200 ] && [ "$(header content-type)" = "image/png" ] && ok "OG-картинка курса (PNG)" || bad "OG-картинка → $CODE $(header content-type) (шрифты в assets/fonts?)"
	fetch /courses/$COURSE -H 'Cookie: access_token=x'
	body_has 'ng-server-context' && warn "с cookie входа страница всё равно SSR (ожидалась клиентская сборка)" || ok "вошедшему — клиентская сборка (index.csr.html)"
else
	[ "$CODE" = 200 ] && body_has '<urlset' && ok "sitemap.xml отдаётся (курса в нём нет — черновик)" || bad "sitemap.xml → $CODE"
fi

echo
echo "Статика и заголовки"
fetch /
JS=$(grep -o 'src="main-[A-Z0-9]*\.js"' "$TMP/body" | head -1 | sed 's/src="//;s/"//')
if [ -n "$JS" ]; then
	fetch "/$JS"
	case "$(header cache-control)" in *immutable*) ok "JS с хэшем кешируется навсегда" ;; *) bad "$JS: Cache-Control «$(header cache-control)»" ;; esac
	case "$(header content-encoding)" in gzip|zstd|br) ;; *) fetch "/$JS" -H 'Accept-Encoding: gzip, zstd'; esac
	case "$(header content-encoding)" in gzip|zstd|br) ok "сжатие ($(header content-encoding))" ;; *) warn "JS без сжатия" ;; esac
else
	warn "не нашёл main-*.js в HTML главной"
fi
fetch /
[ -n "$(header strict-transport-security)" ] && ok "HSTS" || warn "нет Strict-Transport-Security (Caddyfile)"
[ "$(header x-content-type-options)" = "nosniff" ] && ok "X-Content-Type-Options: nosniff" || warn "нет X-Content-Type-Options"
case "$BASE" in
https://*)
	HTTP="http://${BASE#https://}"
	C=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$HTTP/" 2>/dev/null) || true
	C=${C:-000}
	case "$C" in 301|302|307|308) ok "HTTP → HTTPS редирект ($C)" ;; *) warn "http:// ответил $C" ;; esac ;;
esac

echo
printf 'Итог: ✓ %d  ✗ %d  ! %d\n' "$PASS" "$FAIL" "$WARN"
[ "$FAIL" -eq 0 ]
