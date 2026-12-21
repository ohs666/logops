#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
cd "$ROOT_DIR"

usage() {
    cat <<'USAGE'
用法：./database.sh init|record|list|backup|restore|verify|exercise [选项]

init      创建分析历史表，可重复执行
record    将 out/summary.csv 保存为当天的一条分析历史，相同内容重复运行自动去重
list      查看历史记录
backup    将整个业务数据库备份到 var/backups，并生成校验清单
restore   从 --file 指定的备份恢复，默认目标为 logops_recovery
verify    核对 --file 的备份清单与目标数据库
exercise  完成全量备份、恢复到独立数据库、数据核对并保存验证记录

--file 文件       restore、verify 使用的 database.dump 路径
--database 名称   restore、verify、exercise 的目标数据库
--help            显示帮助
USAGE
}

(($#)) || { usage >&2; exit 2; }
ACTION="$1"
shift
case "$ACTION" in
    --help|-h) usage; exit 0 ;;
    init|record|list|backup|restore|verify|exercise) ;;
    *) usage >&2; exit 2 ;;
esac
BACKUP_FILE=''
TARGET_DB=''
while (($#)); do
    case "$1" in
        --file|--database)
            [[ -n "${2:-}" && "$2" != -* ]] || { usage >&2; exit 2; }
            if [[ "$1" == --file ]]; then BACKUP_FILE="$2"; else TARGET_DB="$2"; fi
            shift ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done
case "$ACTION" in
    restore|verify) [[ -n "$BACKUP_FILE" ]] || { usage >&2; exit 2; } ;;
    *) [[ -z "$BACKUP_FILE" ]] || { usage >&2; exit 2; } ;;
esac
if [[ -n "$TARGET_DB" && ! "$ACTION" =~ ^(restore|verify|exercise)$ ]]; then
    usage >&2
    exit 2
fi
[[ -f .env ]] || { echo '请先运行 ./init.sh。' >&2; exit 1; }
set -a
source .env
set +a
: "${DB_NAME:?请运行 ./init.sh 升级数据库配置}"
: "${DB_USER:?缺少 DB_USER}"
TARGET_DB="${TARGET_DB:-${DB_NAME}_recovery}"
for name in "$DB_NAME" "$DB_USER" "$TARGET_DB"; do
    [[ "$name" =~ ^[a-z][a-z0-9_]{0,62}$ ]] || { echo '数据库名和用户须为小写字母开头的字母、数字、下划线，最长 63 字符。' >&2; exit 2; }
done
mkdir -p var
umask 077
# 分析入库、备份和恢复共用此锁，备份文件与业务校验清单对应同一份数据。
exec 7>var/database.lock
flock -x -w 120 7
WORK_DIR=''
cleanup() {
    if [[ -n "$WORK_DIR" ]]; then rm -rf -- "$WORK_DIR"; fi
}
trap cleanup EXIT
trap 'printf "数据库操作 %s 失败，见上方错误。\n" "$ACTION" >&2' ERR

sql() {
    local database="$1"
    shift
    docker compose exec -T db sh -c \
        'export PGPASSWORD="$POSTGRES_PASSWORD"; exec psql -X -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" "$@"' \
        sh -d "$database" "$@"
}

initialize_schema() {
    sql "$DB_NAME" -q <<'SQL'
SET client_min_messages = warning;
CREATE TABLE IF NOT EXISTS analysis_runs (
    report_key text PRIMARY KEY,
    report_date date NOT NULL,
    recorded_at timestamptz NOT NULL DEFAULT current_timestamp,
    total_requests bigint NOT NULL CHECK (total_requests > 0),
    unique_ips bigint NOT NULL CHECK (unique_ips >= 0),
    requests_5xx bigint NOT NULL CHECK (requests_5xx >= 0),
    summary_csv text NOT NULL
);
SQL
}

fingerprint() {
    sql "$1" -qAt <<'SQL' | sha256sum | awk '{print $1}'
SET TIME ZONE 'UTC';
COPY (SELECT * FROM analysis_runs ORDER BY report_key) TO STDOUT WITH CSV HEADER;
SQL
}

row_count() {
    sql "$1" -qAt -c 'SELECT count(*) FROM analysis_runs;' </dev/null
}

backup_database() {
    local count data_hash
    mkdir -p var/backups
    WORK_DIR="$(mktemp -d "$ROOT_DIR/var/backups/.backup.XXXXXX")"
    docker compose exec -T -i=false db sh -c \
        'export PGPASSWORD="$POSTGRES_PASSWORD"; exec pg_dump -Fc --no-owner -U "$POSTGRES_USER" -d "$POSTGRES_DB"' \
        > "$WORK_DIR/database.dump"
    count="$(row_count "$DB_NAME")"
    data_hash="$(fingerprint "$DB_NAME")"
    {
        printf 'created_at=%s\n' "$(date -u +%FT%TZ)"
        printf 'database=%s\n' "$DB_NAME"
        printf 'archive_sha256=%s\n' "$(sha256sum "$WORK_DIR/database.dump" | awk '{print $1}')"
        printf 'rows=%s\n' "$count"
        printf 'data_sha256=%s\n' "$data_hash"
    } > "$WORK_DIR/manifest.txt"
    chmod 600 "$WORK_DIR"/*
    local destination="$ROOT_DIR/var/backups/backup-$(date -u +%Y%m%dT%H%M%S%N)"
    mv -- "$WORK_DIR" "$destination"
    WORK_DIR=''
    BACKUP_FILE="$destination/database.dump"
    printf '全量备份已完成。备份文件\n%s\n' "$BACKUP_FILE"
}

load_manifest() {
    [[ -f "$BACKUP_FILE" ]] || { echo '找不到备份文件。' >&2; return 1; }
    BACKUP_FILE="$(realpath -- "$BACKUP_FILE")"
    [[ -f "${BACKUP_FILE%/*}/manifest.txt" ]] || { echo '缺少同目录 manifest.txt。' >&2; return 1; }
    local manifest="${BACKUP_FILE%/*}/manifest.txt" actual_archive
    EXPECTED_ROWS="$(sed -n 's/^rows=//p' "$manifest")"
    EXPECTED_DATA="$(sed -n 's/^data_sha256=//p' "$manifest")"
    local expected_archive
    expected_archive="$(sed -n 's/^archive_sha256=//p' "$manifest")"
    [[ "$EXPECTED_ROWS" =~ ^[0-9]+$ && "$EXPECTED_DATA" =~ ^[0-9a-f]{64}$ && "$expected_archive" =~ ^[0-9a-f]{64}$ ]] || { echo '备份清单格式无效。' >&2; return 1; }
    actual_archive="$(sha256sum "$BACKUP_FILE" | awk '{print $1}')"
    [[ "$actual_archive" == "$expected_archive" ]] || { echo '备份文件 SHA-256 校验失败。' >&2; return 1; }
}

verify_database() {
    local actual_rows actual_data record
    actual_rows="$(row_count "$TARGET_DB")"
    actual_data="$(fingerprint "$TARGET_DB")"
    record="$ROOT_DIR/var/restore-$(date -u +%Y%m%dT%H%M%S%N).log"
    {
        printf '时间 %s\n备份 %s\n恢复数据库 %s\n' "$(date -u +%FT%TZ)" "$BACKUP_FILE" "$TARGET_DB"
        printf '预期行数 %s\n实际行数 %s\n' "$EXPECTED_ROWS" "$actual_rows"
        printf '预期数据 SHA-256 %s\n实际数据 SHA-256 %s\n' "$EXPECTED_DATA" "$actual_data"
        if [[ "$actual_rows" == "$EXPECTED_ROWS" && "$actual_data" == "$EXPECTED_DATA" ]]; then
            echo '验证结果 PASS'
        else
            echo '验证结果 FAIL'
        fi
    } | tee "$record"
    printf '验证记录 %s\n' "$record"
    [[ "$actual_rows" == "$EXPECTED_ROWS" && "$actual_data" == "$EXPECTED_DATA" ]]
}

restore_database() {
    local exists
    exists="$(sql postgres -qAt -v target="$TARGET_DB" <<'SQL'
SELECT 1 FROM pg_database WHERE datname = :'target';
SQL
)"
    if [[ "$exists" != 1 ]]; then
        docker compose exec -T -i=false db sh -c \
            'export PGPASSWORD="$POSTGRES_PASSWORD"; exec createdb -U "$POSTGRES_USER" --template=template0 "$1"' sh "$TARGET_DB"
    fi
    # pg_restore 在单事务中替换备份包含的对象，失败时数据库事务回滚。
    docker compose exec -T db sh -c \
        'export PGPASSWORD="$POSTGRES_PASSWORD"; exec pg_restore -U "$POSTGRES_USER" --clean --if-exists --no-owner --exit-on-error --single-transaction -d "$1"' \
        sh "$TARGET_DB" < "$BACKUP_FILE"
    verify_database
}

case "$ACTION" in
    init)
        initialize_schema
        echo '分析历史表已就绪。' ;;
    record)
        exec 9<out
        flock -s -w 60 9
        [[ -s out/summary.csv ]] || { echo '请先运行 ./analyze.sh 生成报告。' >&2; exit 1; }
        initialize_schema
        total="$(awk -F '"' '$2=="汇总" && $4=="总请求数" {print $6}' out/summary.csv)"
        ips="$(awk -F '"' '$2=="汇总" && $4=="独立 IP 数" {print $6}' out/summary.csv)"
        errors="$(awk -F '"' '$2=="汇总" && $4=="5xx 请求数" {print $6}' out/summary.csv)"
        for value in "$total" "$ips" "$errors"; do
            [[ "$value" =~ ^[0-9]+$ ]] || { echo '汇总 CSV 缺少有效指标。' >&2; exit 1; }
        done
        day="$(date -u +%F)"
        key="$( { printf '%s\n' "$day"; cat out/summary.csv; } | sha256sum | awk '{print $1}')"
        # 通过 COPY 的标准输入传递完整 CSV，支持超过命令行参数长度限制的报表。
        {
            cat <<'SQL'
BEGIN;
CREATE TEMP TABLE incoming_summary (payload text) ON COMMIT DROP;
COPY incoming_summary FROM STDIN;
SQL
            base64 -w 0 out/summary.csv
            printf '\n\\.\n'
            cat <<'SQL'
INSERT INTO analysis_runs (report_key, report_date, total_requests, unique_ips, requests_5xx, summary_csv)
SELECT :'key', :'day', :'total', :'ips', :'errors', convert_from(decode(payload, 'base64'), 'UTF8')
FROM incoming_summary
ON CONFLICT (report_key) DO NOTHING;
COMMIT;
SQL
        } | sql "$DB_NAME" -q -v key="$key" -v day="$day" -v total="$total" -v ips="$ips" -v errors="$errors"
        echo '分析结果已入库，同一天的相同结果自动去重。' ;;
    list)
        sql "$DB_NAME" -c 'SELECT report_date, recorded_at, total_requests, unique_ips, requests_5xx FROM analysis_runs ORDER BY recorded_at DESC;' </dev/null ;;
    backup) backup_database ;;
    restore) load_manifest; restore_database ;;
    verify) load_manifest; verify_database ;;
    exercise)
        [[ "$TARGET_DB" != "$DB_NAME" ]] || { echo 'exercise 的目标应使用独立恢复数据库。' >&2; exit 2; }
        backup_database
        load_manifest
        restore_database ;;
esac
