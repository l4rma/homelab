#!/bin/sh
# Copies one local-path volume to the NAS as a dated tar.gz, and keeps KEEP_DAYS days of them.
# Runs in the <app>-backup CronJobs, in an Alpine image with sqlite3 (docs/operations/backups.md).
#
#   /source   the app's volume (mounted read-write: sqlite3 needs the -shm file of a WAL database)
#   /work     scratch space (emptyDir)
#   /backup   Catacombs/backups/k8s on TrueNAS (NFS)
#
# The three paths can be changed with SOURCE, WORK and BACKUP (for testing).
#
# Env: APP (required), EXCLUDE (paths under /source to skip, space separated, for example
# "cache log"), KEEP_DAYS (default 14).
#
# SQLite databases are copied with sqlite3's .backup while the app keeps running: a plain file
# copy of a database that is being written can be corrupt. Each copy must pass
# PRAGMA integrity_check, or the job fails. Everything else is copied as files.
set -eu
# The copies hold password hashes and API keys: readable by their owner only (600).
umask 077

: "${APP:?APP is not set}"
KEEP_DAYS=${KEEP_DAYS:-14}
EXCLUDE=${EXCLUDE:-}
SOURCE=${SOURCE:-/source}
WORK=${WORK:-/work}
BACKUP=${BACKUP:-/backup}
stage=$WORK/$APP
dest=$BACKUP/$APP
stamp=$(date -u +%Y-%m-%dT%H%MZ)

rm -rf "$stage"
mkdir -p "$stage" "$dest"
cd "$SOURCE"

# Every file and symlink, without the excluded paths.
set --
for path in $EXCLUDE; do
  set -- "$@" -path "./$path" -prune -o
done
find . "$@" \( -type f -o -type l \) -print > "$WORK/files"

# The SQLite databases: by name, then by the file header.
: > "$WORK/databases"
: > "$WORK/skip"
grep -E '\.(db|db3|sqlite|sqlite3)$' "$WORK/files" | while read -r file; do
  if [ -f "$file" ] && [ "$(head -c 15 "$file")" = "SQLite format 3" ]; then
    echo "$file" >> "$WORK/databases"
    printf '%s\n' "$file" "$file-wal" "$file-shm" "$file-journal" >> "$WORK/skip"
  fi
done

# The other files, as they are. Only filtered when there is something to skip: BusyBox grep
# reads an empty -f file as one empty pattern that matches every line, so -v would drop them all.
if [ -s "$WORK/skip" ]; then
  grep -v -x -F -f "$WORK/skip" "$WORK/files" > "$WORK/copy" || true
else
  cp "$WORK/files" "$WORK/copy"
fi
if [ ! -s "$WORK/copy" ] && [ ! -s "$WORK/databases" ]; then
  echo "nothing to back up in $SOURCE" >&2
  exit 1
fi
if [ -s "$WORK/copy" ]; then
  tar -cf - -T "$WORK/copy" | tar -xf - -C "$stage"
fi
echo "files: $(wc -l < "$WORK/copy")"

# The databases, through sqlite3.
while read -r db; do
  mkdir -p "$stage/$(dirname "$db")"
  sqlite3 -readonly "$db" ".backup '$stage/$db'"
  result=$(sqlite3 "$stage/$db" 'PRAGMA integrity_check;')
  if [ "$result" != "ok" ]; then
    echo "integrity check failed for $db: $result" >&2
    exit 1
  fi
  echo "database: $db ok"
done < "$WORK/databases"

# Write under a temporary name first, so a half-written file never looks like a backup.
tar -czf "$dest/.tmp-$APP-$stamp.tar.gz" -C "$stage" .
mv "$dest/.tmp-$APP-$stamp.tar.gz" "$dest/$APP-$stamp.tar.gz"
rm -rf "$stage"

# Only reached when today's copy was written (set -e).
find "$dest" -name "$APP-*.tar.gz" -mtime +"$((KEEP_DAYS - 1))" -exec rm -f {} +
find "$dest" -name '.tmp-*' -mtime +0 -exec rm -f {} +
ls -l "$dest"
