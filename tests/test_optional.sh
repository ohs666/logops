#!/usr/bin/env bash
# 由隔离克隆中的 test_deploy.sh 调用，复用其已启动的测试服务。
set -Eeuo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
source .env
query() {
    docker compose exec -T -i=false db psql -X -U "$DB_USER" -d "$1" -At -c "$2"
}

make report
before="$(query "$DB_NAME" 'SELECT count(*) FROM analysis_runs;')"
./database.sh record
[[ "$before" == "$(query "$DB_NAME" 'SELECT count(*) FROM analysis_runs;')" ]]
[[ "$(query "$DB_NAME" 'SELECT total_requests FROM analysis_runs LIMIT 1;')" == 100000 ]]
# 大型 CSV 经标准输入入库，覆盖 Linux 单个命令行参数长度的边界。
cp out/summary.csv var/test-summary.csv
awk 'BEGIN {printf "\"测试\",\""; for (i=0; i<160000; i++) printf "x"; print "\",\"1\""}' >> out/summary.csv
./database.sh record
[[ "$(query "$DB_NAME" 'SELECT count(*) FROM analysis_runs WHERE octet_length(summary_csv)>131072;')" == 1 ]]
mv var/test-summary.csv out/summary.csv
before="$(query "$DB_NAME" 'SELECT count(*) FROM analysis_runs;')"
make restore-test
[[ "$before" == "$(query "${DB_NAME}_recovery" 'SELECT count(*) FROM analysis_runs;')" ]]
backup="$(find "$PWD/var/backups" -name database.dump | LC_ALL=C sort | tail -n 1)"

# 独立恢复库中删除数据，随后从同一个全量备份恢复，核对业务库与恢复库。
query "${DB_NAME}_recovery" 'DELETE FROM analysis_runs;' >/dev/null
[[ "$(query "${DB_NAME}_recovery" 'SELECT count(*) FROM analysis_runs;')" == 0 ]]
./database.sh restore --file "$backup"
./database.sh verify --file "$backup"
[[ "$before" == "$(query "$DB_NAME" 'SELECT count(*) FROM analysis_runs;')" ]]
[[ "$before" == "$(query "${DB_NAME}_recovery" 'SELECT count(*) FROM analysis_runs;')" ]]

# 文件损坏在恢复开始前被清单校验发现。
bad="$(mktemp -d)"
cp -- "$backup" "$bad/database.dump"
cp -- "${backup%/*}/manifest.txt" "$bad/manifest.txt"
printf 'corrupted' >> "$bad/database.dump"
status=0
./database.sh restore --file "$bad/database.dump" > "$bad/error.log" 2>&1 || status=$?
[[ "$status" == 1 ]]
grep -q 'SHA-256 校验失败' "$bad/error.log"
rm -rf -- "$bad"

today="$(date +%F)"
for name in index.html report.md summary.csv; do cmp "out/$name" "out/history/$today/$name"; done
make archive
find var/log-archive -type f -name 'web-*.log' | grep -q .
find var/log-archive -type f -name 'db-*.log' | grep -q .
bash tools/compare_images.sh
grep -q '验证结果 PASS' var/restore-*.log
printf '多阶段镜像、七日归档、数据库备份恢复和 Makefile 验收通过。\n'
