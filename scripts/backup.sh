#!/usr/bin/env bash
# Бэкап базы coursehub: pg_dump → gzip в ~/backups (или $BACKUP_DIR), хранится $KEEP_DAYS дней,
# и зашифрованная копия вне сервера (Object Storage через rclone), если она настроена.
#   bash scripts/backup.sh            # вручную (update.sh вызывает его перед миграциями)
#   cron: 30 3 * * * cd ~/coursehub/coursehub-deploy && bash scripts/backup.sh 2>&1 | logger -t coursehub-backup
#   (вывод — в journald: срок хранения логов там 30 дней)
#
# Копия вне сервера (без неё сервер может умереть вместе с бэкапами):
#   BACKUP_REMOTE   — куда класть, например s3:coursehub-backups (remote rclone, см. FIRST-DEPLOY.md)
#   BACKUP_PASSFILE — файл с паролем шифрования (по умолчанию ~/.coursehub-backup-pass, права 600).
#                     Без пароля бэкап не восстановить — храните его ещё и у себя (менеджер паролей)
set -euo pipefail

cd "$(dirname "$0")/.."
BACKUP_DIR="${BACKUP_DIR:-$HOME/backups}"
KEEP_DAYS="${KEEP_DAYS:-14}"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

file="$BACKUP_DIR/coursehub-$(date +%F-%H%M).sql.gz"
tmp="$file.part"
# .part → mv: оборванный дамп не выглядит как готовый бэкап
docker compose exec -T postgres pg_dump -U coursehub coursehub | gzip > "$tmp"
# Пустой или битый архив — ошибка, а не «успешный» бэкап
gzip -t "$tmp"
# wc -c, а не stat -c: у stat разные флаги в Linux и macOS
size=$(wc -c < "$tmp" | tr -d ' ')
[ "$size" -gt 1024 ] || { echo "Бэкап подозрительно мал ($size байт): $tmp" >&2; exit 1; }
mv "$tmp" "$file"
chmod 600 "$file"

find "$BACKUP_DIR" -name 'coursehub-*.sql.gz' -mtime +"$KEEP_DAYS" -delete
echo "$(date '+%F %T') бэкап: $file ($(du -h "$file" | cut -f1))"

# --- Копия вне сервера ---
BACKUP_REMOTE="${BACKUP_REMOTE:-}"
BACKUP_PASSFILE="${BACKUP_PASSFILE:-$HOME/.coursehub-backup-pass}"
if [ -z "$BACKUP_REMOTE" ]; then
	echo "! копия вне сервера не настроена (BACKUP_REMOTE пуст) — бэкап только на этом сервере" >&2
	exit 0
fi
[ -r "$BACKUP_PASSFILE" ] || { echo "Нет файла пароля шифрования: $BACKUP_PASSFILE" >&2; exit 1; }
command -v rclone >/dev/null || { echo "rclone не установлен (sudo apt install rclone)" >&2; exit 1; }

# AES-256 с ключом из пароля (PBKDF2): в облаке лежит только шифрованный файл.
# Восстановление: openssl enc -d -aes-256-cbc -pbkdf2 -pass file:<пароль> -in <файл>.enc | gunzip | psql …
encrypted="$file.enc"
openssl enc -aes-256-cbc -pbkdf2 -salt -pass "file:$BACKUP_PASSFILE" -in "$file" -out "$encrypted"
chmod 600 "$encrypted"
rclone copy --no-traverse "$encrypted" "$BACKUP_REMOTE"
rm -f "$encrypted"
echo "$(date '+%F %T') копия вне сервера: $BACKUP_REMOTE/$(basename "$encrypted")"
