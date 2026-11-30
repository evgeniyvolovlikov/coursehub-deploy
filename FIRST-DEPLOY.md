# Первый выкат CourseHub

`example.com` ниже — условный домен. Везде замените его своим адресом.

Используйте новую пустую БД и отдельные секреты. Не подключайте тома приватного оригинала:
контрольные суммы двух миграций данных отличаются.

Схема: код лежит в трёх репозиториях GitHub, сервер забирает его `git pull`
и сам собирает образы (`docker compose build`). Вход — **только Яндекс ID**: с 07.07.2026
российский сайт не вправе авторизовать через иностранные сервисы (149-ФЗ ст. 8), поэтому
GitHub и Google в проде выключены, бэкенд с ними не стартует.
На старте выключены рассылка, сертификаты, комментарии и поддержка (флаги
`*_ENABLED=false`) — сайт не публикует данные пользователей и не шлёт писем.
Курс после выката остаётся **черновиком**: лендинг работает, курс публикуется, когда
записаны первые модули.

Время: ~2 часа, из них большая часть — ожидание DNS и первой сборки.

---

## 0. Что нужно заранее

- [ ] Собственный домен куплен и настроен
- [ ] VPS: **Ubuntu 24.04**, 2 vCPU, **4 ГБ RAM**, 40 ГБ диска, публичный IPv4.
  Timeweb Cloud: регион — **только Россия** (Москва или Санкт-Петербург). Зарубежные
  регионы (Нидерланды, Германия, Казахстан и др.) нельзя: база с данными пользователей
  обязана быть в РФ (ч. 5 ст. 18 152-ФЗ). Город сервера потом указывается в политике ПДн
  (`OPERATOR.hosting` во фронтенде: «Timeweb Cloud, Москва»)
- [ ] SSH-ключ на вашем компьютере (`ls ~/.ssh/id_ed25519.pub`; нет — `ssh-keygen -t ed25519`)
- [ ] Код находится в репозиториях `coursehub-backend`, `coursehub-frontend`, `coursehub-deploy`; на сервере они клонируются в папки `coursehub-backend`, `coursehub-frontend`, `coursehub-deploy`

## 1. DNS (сделать первым — записи расходятся до нескольких часов)

У регистратора домена, раздел DNS:

| Тип | Имя   | Значение   |
| --- | ----- | ---------- |
| A   | `@`   | IP сервера |
| A   | `www` | IP сервера |

Проверка с вашего компьютера (оба должны вернуть IP сервера):

```bash
dig +short example.com
dig +short www.example.com
```

**Не запускайте Caddy (шаг 7), пока DNS не отвечает правильно**: Let's Encrypt не выдаст
сертификат, а после нескольких неудачных попыток временно заблокирует домен.

## 2. Сервер: пользователь, SSH, файрвол

Первый вход — под root (данные от хостинга):

```bash
ssh root@<IP>

adduser deploy                       # пароль — длинный, сохраните в менеджер паролей
usermod -aG sudo deploy
mkdir -p /home/deploy/.ssh
cp ~/.ssh/authorized_keys /home/deploy/.ssh/ 2>/dev/null || true
chown -R deploy:deploy /home/deploy/.ssh && chmod 700 /home/deploy/.ssh
```

Если хостинг не добавил ваш ключ root-у, с **вашего компьютера**:
`ssh-copy-id deploy@<IP>`.

**Во втором окне терминала** проверьте, что вход по ключу работает: `ssh deploy@<IP>`.
Только после этого отключайте пароли:

```bash
sudo tee /etc/ssh/sshd_config.d/10-hardening.conf > /dev/null <<'EOF'
PasswordAuthentication no
PermitRootLogin no
EOF
sudo systemctl reload ssh

sudo ufw allow OpenSSH
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw allow 443/udp
sudo ufw --force enable
```

Дальше всё — под `deploy`.

## 3. Swap и время

Сборка Angular на 4 ГБ RAM проходит, но swap страхует от падения сборки по памяти:

```bash
sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile
sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab

sudo timedatectl set-timezone Europe/Moscow
timedatectl | grep -i synchronized   # должно быть: yes
```

## 4. Docker

```bash
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker deploy

# Ротация логов: без неё логи контейнеров со временем забьют диск
sudo tee /etc/docker/daemon.json > /dev/null <<'EOF'
{ "log-driver": "json-file", "log-opts": { "max-size": "10m", "max-file": "3" } }
EOF
sudo systemctl restart docker

exit                                 # перезайти, чтобы группа docker применилась
ssh deploy@<IP>
docker compose version               # v2.x
```

Если `get.docker.com` недоступен с сервера — у большинства хостингов есть готовый образ
«Ubuntu + Docker» при создании VPS.

Проверьте, что образы скачиваются: `docker pull node:24-alpine`. Если Docker Hub отвечает
ошибкой или таймаутом (с российских IP так бывает), добавьте зеркало в тот же
`/etc/docker/daemon.json` и перезапустите Docker:

```json
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" },
  "registry-mirrors": ["https://mirror.gcr.io"]
}
```

## 5. Код на сервер

Токен только на чтение: GitHub → Settings → Developer settings → **Fine-grained tokens** →
Generate new token:

- Repository access: **Only select repositories** → три репозитория coursehub
- Permissions → Repository → **Contents: Read-only**
- Expiration: 1 год (поставьте напоминание продлить)

```bash
git config --global credential.helper store   # токен сохранится в ~/.git-credentials
mkdir -p ~/coursehub && cd ~/coursehub
# Репозитории и папки называются coursehub-backend / coursehub-frontend / coursehub-deploy: так их ждут
# docker-compose.yml и скрипты (иначе задайте BACKEND_DIR / FRONTEND_DIR в .env)
git clone https://github.com/<ваш-логин>/coursehub-backend.git coursehub-backend
# Username: ваш логин, Password: ТОКЕН (не пароль GitHub)
git clone https://github.com/<ваш-логин>/coursehub-frontend.git coursehub-frontend
git clone https://github.com/<ваш-логин>/coursehub-deploy.git coursehub-deploy
chmod 600 ~/.git-credentials
```

## 6. Приложение Яндекс ID для прода

Отдельное от локального. [oauth.yandex.ru](https://oauth.yandex.ru) → «Создать приложение» → «Для авторизации пользователей»
→ платформа «Веб-сервисы»:

- Redirect URI: `https://example.com/api/auth/yandex/callback`
- Suggest Hostname: `https://example.com`
- Доступы: логин, имя и фамилия; портрет пользователя. Доступ к почте **не** включайте

Сохраните **ClientID** и **Client secret** — без них бэкенд не стартует: это единственный способ входа.

## 7. Настройки и запуск

```bash
cd ~/coursehub/coursehub-deploy
cp .env.example .env
chmod 600 .env
openssl rand -hex 24      # → POSTGRES_PASSWORD
openssl rand -hex 24      # → REDIS_PASSWORD
openssl rand -hex 32      # → JWT_SECRET
nano .env
```

Заполнить:

- `DOMAIN` — ваш домен без схемы и слэша (в примере пустой)
- `PREVIEW_TOKEN` — `openssl rand -hex 16` (закрытый режим включён, раздел 8а)
- `POSTGRES_PASSWORD`, `REDIS_PASSWORD`, `JWT_SECRET` — значения из openssl выше (новые, не локальные)
- `YANDEX_CLIENT_ID`, `YANDEX_CLIENT_SECRET` — из шага 6
- `ADMIN_YANDEX_LOGIN` — ваш логин в Яндексе (без `@yandex.ru`): вход под ним получает
  роль администратора. Почту сайт не запрашивает и не хранит
- `*_ENABLED` — оставить `false`
- `SMTP_*`, `SUPPORT_EMAIL`, `SENTRY_DSN` — пока пусто (писем на старте нет)

Запуск:

```bash
docker compose --profile tools build                     # 5–15 минут, вместе с образом миграций
docker compose up -d postgres redis
docker compose --profile tools run --rm migrate
docker compose up -d
docker compose ps                                        # всё Up / healthy
bash scripts/smoke.sh https://example.com
```

В smoke допустимо `!` (предупреждение) «курс не опубликован» — так и должно быть
до публикации. `✗` быть не должно.

## 8. Первый вход и проверка

1. Откройте `https://example.com` — заглушка «Сайт в разработке» (закрытый режим, раздел 8а).
   Затем ссылку `https://example.com/?preview=<PREVIEW_TOKEN>` — лендинг, замок HTTPS в адресной строке.
2. «Войти» → Яндекс ID → вернулись на сайт, имя в шапке.
3. В меню аккаунта есть админские разделы (редактор курса, аналитика) —
   значит, роль ADMIN выдана; на пустой БД такой вход создаёт администратора.
   Нет — логин Яндекса не совпал с `ADMIN_YANDEX_LOGIN` (проверьте опечатку, затем
   `docker compose up -d backend`, выйти и войти снова).
4. Создайте свой курс в кабинете администратора, добавьте модули, уроки и статьи,
   затем опубликуйте курс, когда материалы готовы. Регрессионный seed не запускайте.
   Укажите слаг в COURSE_SLUG в .env и повторите smoke с REQUIRE_COURSE=1.

## 8а. Закрытый режим до запуска

Пока сайт не готов для всех, в `.env` стоит `PREVIEW_MODE=on`: любой посетитель видит
заглушку «Сайт в разработке», а API закрыт. Настоящий сайт открывается по ссылке:

```
https://example.com/?preview=<PREVIEW_TOKEN>
```

Ссылка ставит cookie на 30 дней и убирает токен из адреса. Дайте её юристу или
работодателю. Весь сайт в этом режиме отдаёт `X-Robots-Tag: noindex`, поэтому поисковики
его не проиндексируют.

```bash
# Токен: только [a-z0-9], не короче 16 символов
openssl rand -hex 16          # → вставить в .env: PREVIEW_TOKEN=...

# Закрыть доступ всем, у кого была ссылка: сменить PREVIEW_TOKEN, затем
docker compose up -d caddy

# Публичный запуск: PREVIEW_MODE=off, затем
docker compose up -d caddy
```

Если `PREVIEW_TOKEN` пуст или короче 16 символов при `PREVIEW_MODE=on`, сайт закрыт для
всех, включая вас. Это защита от ошибки настройки, её ловит и `scripts/preflight.sh`.

## 9. Логи: хранить не дольше 30 дней

Логи контейнеров идут в journald сервера (в них есть IP — это персональные данные).
Политика конфиденциальности обещает хранить их не дольше 30 дней:

```bash
sudo mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nMaxRetentionSec=30day\nSystemMaxUse=1G\n' | sudo tee /etc/systemd/journald.conf.d/coursehub.conf
sudo systemctl restart systemd-journald
# в .env раскомментировать: COMPOSE_FILE=docker-compose.yml:logging.journald.yml
docker compose up -d
docker compose logs --tail 20 backend     # логи по-прежнему видны
```

## 10. Бэкапы: на сервере и зашифрованная копия в облаке

Бэкап на том же сервере не спасёт, если пропадёт сервер, поэтому каждую ночь
зашифрованная копия уходит в Object Storage Timeweb.

1. Timeweb Cloud → «S3-хранилище» → создать приватный бакет `coursehub-backups`, взять
   Access Key и Secret Key.
2. На сервере:
   ```bash
   sudo apt install -y rclone
   rclone config create s3 s3 provider Other endpoint https://s3.twcstorage.ru \
     access_key_id <ACCESS_KEY> secret_access_key <SECRET_KEY> acl private
   rclone lsd s3:            # должен показать coursehub-backups
   openssl rand -hex 32 > ~/.coursehub-backup-pass && chmod 600 ~/.coursehub-backup-pass
   ```
   Адрес endpoint сверьте в кабинете Timeweb (раздел бакета → «Подключение»).
   **Сохраните пароль из `~/.coursehub-backup-pass` в своём менеджере паролей**: без него
   облачную копию не расшифровать, а вместе с сервером пропадёт и файл.
3. Проверка и расписание:
   ```bash
   BACKUP_REMOTE=s3:coursehub-backups bash scripts/backup.sh   # «копия вне сервера: …»
   rclone ls s3:coursehub-backups
   crontab -e
   ```
   Строка (каждую ночь в 03:30; на сервере хранятся 14 дней, в облаке — по правилу
   жизненного цикла бакета, например 30 дней):
   ```
   30 3 * * * cd /home/deploy/coursehub/coursehub-deploy && BACKUP_REMOTE=s3:coursehub-backups bash scripts/backup.sh 2>&1 | logger -t coursehub-backup
   ```
   Результат: `journalctl -t coursehub-backup --since today`.

Восстановление из облачной копии:

```bash
rclone copy s3:coursehub-backups/coursehub-<дата>.sql.gz.enc ~/restore/
openssl enc -d -aes-256-cbc -pbkdf2 -pass file:$HOME/.coursehub-backup-pass \
  -in ~/restore/coursehub-<дата>.sql.gz.enc -out ~/restore/coursehub-<дата>.sql.gz
# дальше — как в «Откате»: gunzip -c … | docker compose exec -T postgres psql -U coursehub coursehub
```

## Обновление (после каждого пуша в main)

```bash
cd ~/coursehub/coursehub-deploy
bash scripts/update.sh
```

Скрипт: `git pull` трёх репозиториев → сборка (сайт пока работает на старой версии) →
бэкап → миграции → перезапуск → smoke.

## Откат

```bash
cd ~/coursehub/coursehub-backend && git log --oneline -5     # найти последний рабочий коммит
git checkout <hash>                                  # то же для coursehub-frontend при необходимости
cd ../coursehub-deploy && docker compose build && docker compose up -d
```

Миграции базы назад не откатываются. Если новая миграция испортила данные —
восстановление из бэкапа, сделанного `update.sh` перед миграцией:

```bash
docker compose stop backend
docker compose exec -T postgres psql -U coursehub -d postgres -c 'DROP DATABASE coursehub' -c 'CREATE DATABASE coursehub OWNER coursehub'
gunzip -c ~/backups/coursehub-<дата>.sql.gz | docker compose exec -T postgres psql -U coursehub coursehub
docker compose up -d
```

Вернуться на свежий код: `git checkout main` в репозиториях.

## Потом (не блокирует выкат)

- **Выключенные функции** (рассылка, сертификаты, отзывы, комментарии, поддержка): флаг
  `FEATURES` во фронтенде + `<NAME>_ENABLED=true` в `.env` → пересборка фронта и
  `docker compose up -d backend`. Перед включением — юридические документы под функцию
  (согласие на распространение ПДн для публичного, согласие на рассылку)
- **Почта** (нужна рассылке и поддержке): SMTP провайдера + SPF/DKIM/DMARC в DNS
- **Мониторинг**: UptimeRobot на `https://example.com/api/health/ready`; Sentry — только
  self-hosted в РФ (иначе трансграничная передача ПДн)
- **Юридическое**: политика ПДн, согласие на обработку, соглашение, cookie, уведомление РКН
