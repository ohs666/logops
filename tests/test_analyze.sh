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

assert_hour_order() {
    local output_dir="$1"
    local expected="$2"
    diff -u "$expected" <(sed -n '/^## 按小时统计$/,$s/^| \(.*\) | \([0-9][0-9]*\) |$/\1 \2/p' "$output_dir/report.md")
    diff -u "$expected" <(sed -n 's/^"小时趋势","\(.*\)","\([0-9][0-9]*\)"$/\1 \2/p' "$output_dir/summary.csv")
    diff -u "$expected" <(sed -n 's/^<tr><td>\([^<]* [0-9][0-9]:00\)<\/td><td>\([0-9][0-9]*\)<\/td><\/tr>$/\1 \2/p' "$output_dir/index.html")
    diff -u "$expected" <(sed -n 's/.*<strong class="hour-count">\([0-9][0-9]*\)<\/strong>.*<span class="hour-time">\([^<]*\)<\/span>.*/\2 \1/p' "$output_dir/index.html")
}

cat > "$TEST_OUTPUT/expected-hours.txt" <<'EOF'
01/Jan/2025 08:00 3
01/Jan/2025 09:00 2
01/Jan/2025 10:00 2
01/Jan/2025 11:00 2
01/Jan/2025 12:00 2
01/Jan/2025 13:00 1
EOF
assert_hour_order "$TEST_OUTPUT" "$TEST_OUTPUT/expected-hours.txt"
grep -Fq '高峰时段 01/Jan/2025 08:00–08:59 · 3 次请求' "$TEST_OUTPUT/index.html"
grep -Fq '5xx 错误率 25.00%' "$TEST_OUTPUT/index.html"

cat > "$TEST_OUTPUT/cross-month.log" <<'EOF'
192.0.2.1 - - [01/Feb/2025:00:00:00 +0000] "GET / HTTP/1.1" 200 100 "-" "test"
192.0.2.1 - - [31/Jan/2025:23:59:59 +0000] "GET / HTTP/1.1" 200 100 "-" "test"
EOF
cat > "$TEST_OUTPUT/expected-cross-month.txt" <<'EOF'
31/Jan/2025 23:00 1
01/Feb/2025 00:00 1
EOF
bash "$ROOT_DIR/analyze.sh" --log "$TEST_OUTPUT/cross-month.log" --out "$TEST_OUTPUT/cross-month"
assert_hour_order "$TEST_OUTPUT/cross-month" "$TEST_OUTPUT/expected-cross-month.txt"
grep -Fq '高峰时段 31/Jan/2025 23:00–23:59 · 1 次请求' "$TEST_OUTPUT/cross-month/index.html"
grep -Fq '5xx 错误率 0.00%' "$TEST_OUTPUT/cross-month/index.html"

top_exit=0
bash "$ROOT_DIR/analyze.sh" --top 0 2>"$TEST_OUTPUT/top-error.txt" || top_exit=$?
[[ "$top_exit" == 2 ]]
[[ "$(cat "$TEST_OUTPUT/top-error.txt")" == '--top 必须是 1 到 100 之间的整数。' ]]

SAMPLE_LOG="$TEST_OUTPUT/sample.log"
SAMPLE_OUTPUT="$TEST_OUTPUT/sample-output"
bash "$ROOT_DIR/tools/generate_sample_log.sh" --output "$SAMPLE_LOG" --lines 100000
[[ "$(wc -l < "$SAMPLE_LOG" | tr -d '[:space:]')" == 100000 ]]
bash "$ROOT_DIR/analyze.sh" --log "$SAMPLE_LOG" --top 10 --out "$SAMPLE_OUTPUT"
grep -Fq -- '- 有效请求：100000' "$SAMPLE_OUTPUT/report.md"
grep -Fq -- '- 独立 IP：240' "$SAMPLE_OUTPUT/report.md"
grep -Fq -- '- 5xx 请求：18181' "$SAMPLE_OUTPUT/report.md"
grep -Fq '5xx 错误率 18.18%' "$SAMPLE_OUTPUT/index.html"

bash "$ROOT_DIR/tests/test_m2_history.sh"

printf '日志分析测试通过。\n'
