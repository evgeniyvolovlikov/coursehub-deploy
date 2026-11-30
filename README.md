# CourseHub — Deploy

Что поднимается: PostgreSQL, Redis, бэкенд (NestJS), SSR-фронтенд (Angular) и Caddy
(принимает HTTPS на 80/443, сам выпускает сертификат, раздаёт /api → бэкенд, остальное → фронтенд).

## Два независимых способа запуска

- Публичное портфолио: импортировать frontend в Vercel, без PostgreSQL, Redis, OAuth и секретов.
  Инструкция в README frontend. Данный Compose для Vercel не требуется.
- Собственная образовательная платформа: Docker Compose ниже, свой домен и реальные учётные записи.

Публичная версия рассчитана исключительно на новую БД: Compose-проект, БД и пользователь
называются `coursehub`. Не подключайте существующие тома приватного проекта и не переносите
его `.env`: исторические миграции данных в публичной версии отличаются.

## Что нужно заранее

1. Сервер (VPS) с Docker и Docker Compose v2.
2. Домен, A-запись которого указывает на IP сервера (и www — по желанию).
3. Открытые порты 80 и 443.
4. Папки рядом: `coursehub-backend/`, `coursehub-frontend/`, `coursehub-deploy/` (эта). Репозитории называются `coursehub-backend`, `coursehub-frontend`, `coursehub-deploy`. Клонируйте их рядом.

## Предрелизная проверка

```bash
bash scripts/preflight.sh
```

Проверяет оба соседних репозитория и конфигурацию Compose без выката.
Миграции, регрессионный seed, его сверка и два запуска demo seed используют собственные временные PostgreSQL и Redis
на loopback-портах 55439/56389. Seed запускается из временной папки с отдельным окружением,
без рабочего `.env`. Контейнеры удаляются по их ID, рабочие сервисы не останавливаются.
`--fast` пропускает сборку Docker-образов; для полной проверки запускайте без флага.
Docker-образы собираются из `git archive HEAD`, без локальных неотслеживаемых файлов.
Перед запуском сохраните изменения в git. Для нестандартных имён папок передайте
`BACKEND_DIR` и `FRONTEND_DIR` как относительные от deploy или абсолютные пути.
По умолчанию локальный `.env` не проверяется; для проверки нового production `.env`
запустите `CHECK_DEPLOY_ENV=1 bash scripts/preflight.sh`.
Логи проверок — `.preflight-logs/`.

## Первый запуск

Пошагово с нуля (сервер, DNS, Docker, OAuth, бэкапы) — **[FIRST-DEPLOY.md](FIRST-DEPLOY.md)**.
Коротко:

```bash
cd coursehub-deploy
cp .env.example .env        # заполнить: DOMAIN, пароли, секреты, OAuth
docker compose --profile tools build   # вместе с образом миграций
docker compose up -d postgres redis
docker compose --profile tools run --rm migrate
docker compose up -d
```

После запуска войдите под `ADMIN_YANDEX_LOGIN` и создайте курс, модули, уроки и статьи
в существующих редакторах. На чистой базе администратор создаётся при первом таком входе.
Не запускайте регрессионный `dist/src/seed.js` на клиентском сервере: это регрессионный силлабус.
Локальный `pnpm db:seed` разрешён только в development/test (см. Backend README).
В production заполните реквизиты оператора и тексты сайта во frontend до публичного открытия.

Проверка: `https://<домен>/?preview=<PREVIEW_TOKEN>` — лендинг, `https://<домен>/api/health` —
`ok`, `https://<домен>/sitemap.xml` — список страниц. Без ссылки с токеном в закрытом режиме
любой адрес отдаёт заглушку.

## Закрытый режим до запуска

`PREVIEW_MODE=on` в `.env`: всем показывается «Сайт в разработке», API закрыт, сайт не
индексируется. Настоящий сайт открывается по ссылке `https://<домен>/?preview=<PREVIEW_TOKEN>`
(cookie на 30 дней): её можно дать юристу или работодателю. Публичный запуск —
`PREVIEW_MODE=off` и `docker compose up -d caddy`. Подробно — FIRST-DEPLOY.md, раздел 8а.

## Обновление после изменений в коде

```bash
bash scripts/update.sh    # pull → build → бэкап → миграции → перезапуск → smoke
```

## Полезное

- Логи: `docker compose logs -f backend` (или frontend, caddy).
- Смоук-тест закрытого сайта: `PREVIEW_TOKEN=... bash scripts/smoke.sh https://<домен>`.
- Проверка своего опубликованного курса: `COURSE_SLUG=my-course REQUIRE_COURSE=1 bash scripts/smoke.sh https://<домен>`.
- Бэкап базы: `bash scripts/backup.sh` (по cron — см. FIRST-DEPLOY.md, шаг 9).
- Данные базы, Redis и сертификаты лежат в docker-томах и переживают перезапуск.

## Лицензия

Собственный код — [MIT](LICENSE). Сторонние образы и компоненты сохраняют свои лицензии.
