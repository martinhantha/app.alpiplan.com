#!/bin/bash
# pipefail: without it a failing pg_dump in "pg_dump | gzip" went unnoticed and an empty
# 20-byte .sql.gz was uploaded as a "successful" backup.
set -eo pipefail

# BACKUP_TAG (optional): folder suffix, e.g. "pre-migrate" for the backup the deploy makes before migrations.
DATE=$(date +%F_%H-%M)${BACKUP_TAG:+_${BACKUP_TAG}}
DB_BACKUP_FILE="/backups/alpiplan_db_${DATE}.sql.gz"
# Keep every backup of the last RETENTION_DAYS days; of older ones only the first complete backup
# of each month (valid DB dump + images) is kept forever. "backup.sh --dry-run-cleanup" only shows what would be deleted.
RETENTION_DAYS=21
CLEANUP_DRY_RUN=false
[ "${1:-}" = "--dry-run-cleanup" ] && CLEANUP_DRY_RUN=true

echo "=== [$(date)] Starting Alpiplan backup ==="

# --- Database Backup ---
# A gzip of empty input is 20 bytes: a dump must contain at least one CREATE TABLE, otherwise it is not uploaded.
has_tables() { (set +o pipefail; gzip -dc "$1" 2>/dev/null | grep -q -m1 "CREATE TABLE"); }

dump_ok=false
for attempt in 1 2 3; do
  echo "→ Dumping PostgreSQL database (${DB_USERNAME}@${DB_HOST}:${DB_PORT}/${DB_NAME}, attempt ${attempt})..."
  if PGPASSWORD="${DB_PASSWORD}" pg_dump -w \
       -h "${DB_HOST}" \
       -p "${DB_PORT}" \
       -U "${DB_USERNAME}" \
       -d "${DB_NAME}" \
       | gzip > "${DB_BACKUP_FILE}" \
     && has_tables "${DB_BACKUP_FILE}"; then
    dump_ok=true
    break
  fi
  echo "✖ Dump failed or empty ($(wc -c < "${DB_BACKUP_FILE}" | tr -d ' ') bytes), retrying in 30s..."
  sleep 30
done

if [ "$dump_ok" != true ]; then
  rm -f "${DB_BACKUP_FILE}"
  echo "✖ [$(date)] Database dump failed 3 times, backup aborted (nothing uploaded)."
  exit 1
fi

echo "✅ Database dump created: ${DB_BACKUP_FILE} ($(wc -c < "${DB_BACKUP_FILE}" | tr -d ' ') bytes)"

# --- Upload DB backup ---
# --no-progress: without a TTY the progress bar is written into the log as endless \r lines
# (a never-truncated cron.log grew to ~13 GB and filled the disk on the server).
echo "→ Uploading DB backup..."
aws s3 cp "${DB_BACKUP_FILE}" "s3://${AWS_BACKUP_BUCKET}/db/${DATE}/" \
  --no-progress \
  --endpoint-url="${AWS_ENDPOINT}" \
  --region "${AWS_REGION}"

# --- Sync asset bucket to backup bucket ---
# Alpiplan has no asset bucket yet; as soon as AWS_BUCKET is set, its files are backed up like in the other projects.
if [ -n "${AWS_BUCKET:-}" ]; then
  echo "→ Syncing object storage..."
  aws s3 sync \
    "s3://${AWS_BUCKET}/" \
    "s3://${AWS_BACKUP_BUCKET}/files/${DATE}/" \
    --no-progress \
    --endpoint-url="${AWS_ENDPOINT}" \
    --region "${AWS_REGION}" \
    --exclude "cache/*"
else
  echo "→ No AWS_BUCKET set, database only."
fi

# --- Cleanup local backups ---
find /backups -type f -name "alpiplan_db_*.sql.gz" -mtime +${RETENTION_DAYS} -delete
echo "→ Cleaned up local DB backups older than ${RETENTION_DAYS} days."

# --- Cleanup old S3 backups ---
# Folder names: YYYY-MM-DD_HH-MM[_tag], under db/ (one .sql.gz each) and files/ (image copy).
cleanup_s3() {
  local cutoff db_list files_list to_delete folder
  # BusyBox date understands "-d @<epoch>"; without a cutoff nothing is deleted
  cutoff=$(date -u -d "@$(($(date +%s) - RETENTION_DAYS * 86400))" +%F 2>/dev/null) || cutoff=""
  [[ "$cutoff" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "✖ Could not compute cutoff date, skipping S3 cleanup."; return 0; }
  echo "→ S3 cleanup: keep everything since ${cutoff}, before that the first complete backup per month"

  # a failed listing must never lead to deletions
  db_list=$(aws s3 ls "s3://${AWS_BACKUP_BUCKET}/db/" --recursive --endpoint-url "${AWS_ENDPOINT}" --region "${AWS_REGION}") \
    || { echo "✖ Could not list db/, skipping S3 cleanup."; return 0; }
  files_list=$(aws s3 ls "s3://${AWS_BACKUP_BUCKET}/files/" --endpoint-url "${AWS_ENDPOINT}" --region "${AWS_REGION}") \
    || { echo "✖ Could not list files/, skipping S3 cleanup."; return 0; }

  # one line per folder: "<folder> <db dump size> <has images 0|1>", sorted oldest first
  to_delete=$(
    {
      echo "$db_list" | awk '$4 ~ /^db\/[^\/]+\/[^\/]+\.sql\.gz$/ { split($4, p, "/"); print "D", p[2], $3 }'
      echo "$files_list" | awk '$1 == "PRE" { f = $2; sub(/\/$/, "", f); print "F", f }'
    } | awk '
      $1 == "D" { seen[$2] = 1; if ($3 + 0 > size[$2] + 0) size[$2] = $3 }
      $1 == "F" { seen[$2] = 1; img[$2] = 1 }
      END { for (f in seen) print f, size[f] + 0, img[f] + 0 }
    ' | sort | awk -v cutoff="$cutoff" '
      { n++; name[n] = $1; size[n] = $2; img[n] = $3 }
      END {
        # monthly keeper: first backup with a real dump (>1 KB, empty dumps are 20 B) and images,
        # if the month has none of those, the first one with a real dump
        for (i = 1; i <= n; i++) {
          m = substr(name[i], 1, 7)
          if (size[i] > 1024 && img[i] && !(m in full)) full[m] = name[i]
          if (size[i] > 1024 && !(m in dbonly)) dbonly[m] = name[i]
        }
        for (i = 1; i <= n; i++) {
          f = name[i]
          if (f !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]_/) continue  # unknown names: never touch
          if (substr(f, 1, 10) >= cutoff) continue
          m = substr(f, 1, 7)
          keep = (m in full) ? full[m] : dbonly[m]
          if (f == keep) continue
          print f
        }
      }'
  )

  if [[ -z "$to_delete" ]]; then echo "  nothing to delete"; return 0; fi
  echo "  $(echo "$to_delete" | wc -l | tr -d ' ') old backup folder(s) to delete"
  while read -r folder; do
    [[ -n "$folder" ]] || continue
    if [[ "$CLEANUP_DRY_RUN" == true ]]; then echo "  (dry run) would delete ${folder}"; continue; fi
    echo "  → Delete ${folder}"
    for prefix in db files; do
      aws s3 rm "s3://${AWS_BACKUP_BUCKET}/${prefix}/${folder}/" --recursive --only-show-errors \
        --endpoint-url "${AWS_ENDPOINT}" --region "${AWS_REGION}" || echo "    Delete warn (${prefix}/${folder})"
    done
  done <<< "$to_delete"
}

cleanup_s3

echo "✅ Backup complete! Finished at $(date)"
echo "BACKUP_FOLDER=${DATE}"
echo "========================================="
