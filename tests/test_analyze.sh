#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_OUTPUT="$(mktemp -d)"
trap 'rm -rf "$TEST_OUTPUT"' EXIT

bash "$ROOT_DIR/analyze.sh" \
    --log "$ROOT_DIR/tests/fixtures/access.log" \
    --top 2 \
    --out "$TEST_OUTPUT"

grep -Fq -- '- 有效请求：12' "$TEST_OUTPUT/report.md"
grep -Fq -- '- 独立 IP：7' "$TEST_OUTPUT/report.md"
grep -Fq -- '- 5xx 请求：3' "$TEST_OUTPUT/report.md"
grep -Fq -- '| 3 | `/docs` |' "$TEST_OUTPUT/report.md"
grep -Fq -- '| 500 | 1 |' "$TEST_OUTPUT/report.md"
grep -Fq -- '| 502 | 1 |' "$TEST_OUTPUT/report.md"
grep -Fq -- '| 503 | 1 |' "$TEST_OUTPUT/report.md"
grep -Fq -- '| 01/Jan/2025 08:00 | 3 |' "$TEST_OUTPUT/report.md"
grep -Fq -- '"汇总","总请求数","12"' "$TEST_OUTPUT/summary.csv"
grep -Fq -- '"汇总","独立 IP 数","7"' "$TEST_OUTPUT/summary.csv"
grep -Fq -- 'Logops 访问日志报告' "$TEST_OUTPUT/index.html"

# 小时排序覆盖并列次数及跨月，三类输出使用同一时间顺序。
cat > "$TEST_OUTPUT/cross-month.log" <<'EOF'
192.0.2.1 - - [01/Feb/2025:00:00:00 +0000] "GET / HTTP/1.1" 200 100 "-" "test"
192.0.2.1 - - [31/Jan/2025:23:59:59 +0000] "GET / HTTP/1.1" 200 100 "-" "test"
EOF
bash "$ROOT_DIR/analyze.sh" --log "$TEST_OUTPUT/cross-month.log" --out "$TEST_OUTPUT/cross-month"
printf '%s\n' '31/Jan/2025 23:00' '01/Feb/2025 00:00' > "$TEST_OUTPUT/expected-hours"
sed -n 's/^"小时趋势","\([^"]*\)",.*$/\1/p' "$TEST_OUTPUT/cross-month/summary.csv" > "$TEST_OUTPUT/actual-hours"
diff -u "$TEST_OUTPUT/expected-hours" "$TEST_OUTPUT/actual-hours"
top_status=0
bash "$ROOT_DIR/analyze.sh" --top 0 >/dev/null 2>&1 || top_status=$?
[[ "$top_status" == 2 ]]

SAMPLE_LOG="$TEST_OUTPUT/sample.log"
SAMPLE_OUTPUT="$TEST_OUTPUT/sample-output"
bash "$ROOT_DIR/tools/generate_sample_log.sh" --output "$SAMPLE_LOG" --lines 100000
[[ "$(wc -l < "$SAMPLE_LOG" | tr -d '[:space:]')" == 100000 ]]
bash "$ROOT_DIR/analyze.sh" --log "$SAMPLE_LOG" --top 10 --out "$SAMPLE_OUTPUT"
grep -Fq -- '- 有效请求：100000' "$SAMPLE_OUTPUT/report.md"
grep -Fq -- '- 独立 IP：240' "$SAMPLE_OUTPUT/report.md"
grep -Fq -- '- 5xx 请求：18181' "$SAMPLE_OUTPUT/report.md"

printf '日志分析测试通过。\n'
bash "$ROOT_DIR/tests/test_m2_history.sh"
