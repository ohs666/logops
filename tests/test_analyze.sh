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

SAMPLE_LOG="$TEST_OUTPUT/sample.log"
SAMPLE_OUTPUT="$TEST_OUTPUT/sample-output"
bash "$ROOT_DIR/tools/generate_sample_log.sh" --output "$SAMPLE_LOG" --lines 100000
[[ "$(wc -l < "$SAMPLE_LOG" | tr -d '[:space:]')" == 100000 ]]
bash "$ROOT_DIR/analyze.sh" --log "$SAMPLE_LOG" --top 10 --out "$SAMPLE_OUTPUT"
grep -Fq -- '- 有效请求：100000' "$SAMPLE_OUTPUT/report.md"
grep -Fq -- '- 独立 IP：240' "$SAMPLE_OUTPUT/report.md"
grep -Fq -- '- 5xx 请求：18181' "$SAMPLE_OUTPUT/report.md"

printf '日志分析测试通过。\n'
