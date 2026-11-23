#!/bin/sh
# Nightly WordPress database backup -> S3 (MinIO locally, AWS S3 in production)
set -eu
set -o pipefail

: "${DB_HOST:=db}"
: "${DB_NAME:=wordpress}"
: "${DB_USER:?DB_USER is required}"
: "${DB_PASSWORD:?DB_PASSWORD is required}"
: "${S3_ENDPOINT:=http://s3:9000}"
: "${S3_BUCKET:=bsf-backups}"
export AWS_ACCESS_KEY_ID="${S3_ACCESS_KEY:?S3_ACCESS_KEY is required}"
export AWS_SECRET_ACCESS_KEY="${S3_SECRET_KEY:?S3_SECRET_KEY is required}"
export AWS_DEFAULT_REGION=us-east-1
S3="aws --endpoint-url $S3_ENDPOINT s3"

STAMP=$(date -u +%Y%m%d-%H%M%S)
FILE=/tmp/wordpress-$STAMP.sql.gz
trap 'rm -f "$FILE"' EXIT

echo "[backup] dumping database ..."
export MYSQL_PWD="$DB_PASSWORD"
mariadb-dump -h "$DB_HOST" -u "$DB_USER" \
  --single-transaction --routines --triggers --events \
  --databases "$DB_NAME" | gzip > "$FILE"

echo "[backup] verifying dump ..."
gzip -t "$FILE"
SIZE=$(wc -c < "$FILE")
[ "$SIZE" -gt 1024 ] || { echo "[backup] ERROR: dump too small ($SIZE bytes)"; exit 1; }
zcat "$FILE" | tail -n 1 | grep -q "Dump completed" || { echo "[backup] ERROR: dump incomplete"; exit 1; }

echo "[backup] uploading ..."
$S3 ls "s3://$S3_BUCKET" >/dev/null 2>&1 || $S3 mb "s3://$S3_BUCKET"
KEY="site-x/$(basename "$FILE")"
$S3 cp "$FILE" "s3://$S3_BUCKET/$KEY"
aws --endpoint-url "$S3_ENDPOINT" s3api head-object --bucket "$S3_BUCKET" --key "$KEY" >/dev/null

echo "[backup] done: s3://$S3_BUCKET/$KEY ($SIZE bytes)"
