#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="$ROOT_DIR/data/logs/access.log"
TOP_COUNT=10
OUTPUT_DIR="$ROOT_DIR/out"

usage() {
    cat <<'USAGE'
用法：./analyze.sh [--log 文件] [--top 数量] [--out 目录] [--help]

分析 Nginx combined 格式访问日志，生成 report.md、summary.csv 和 index.html。
默认日志为 data/logs/access.log，默认显示前 10 个页面，结果写入 out。
每次运行维护最近 7 个自然日的报告归档；部署的默认 out 还归档 web 容器日志。
USAGE
}

while (($# > 0)); do
    case "$1" in
        --log)
            [[ ${2:-} && "$2" != -* ]] || { usage >&2; exit 2; }
            LOG_FILE="$2"
            shift
            ;;
        --top)
            [[ ${2:-} && "$2" != -* ]] || { usage >&2; exit 2; }
            TOP_COUNT="$2"
            shift
            ;;
        --out)
            [[ ${2:-} && "$2" != -* ]] || { usage >&2; exit 2; }
            OUTPUT_DIR="$2"
            shift
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            printf '未知参数：%s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

if [[ ! "$TOP_COUNT" =~ ^([1-9][0-9]?|100)$ ]]; then
    printf '%s\n' '--top 必须是 1 到 100 之间的整数。' >&2
    exit 2
fi
if [[ "$LOG_FILE" != /* ]]; then
    LOG_FILE="$ROOT_DIR/$LOG_FILE"
fi
if [[ "$OUTPUT_DIR" != /* ]]; then
    OUTPUT_DIR="$ROOT_DIR/$OUTPUT_DIR"
fi
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd -- "$OUTPUT_DIR" && pwd -P)"
TEMP_DIR="$(mktemp -d "$OUTPUT_DIR/.analyze.XXXXXX")"
fallback_lock=''
cleanup() {
    rm -rf -- "$TEMP_DIR"
    if [[ -n "$fallback_lock" ]]; then rmdir -- "$fallback_lock"; fi
}
trap cleanup EXIT

# Linux 使用内核文件锁；Git Bash 缺少 flock 时以目录锁避免并发覆盖。
if command -v flock >/dev/null; then
    exec 9<"$OUTPUT_DIR"
    flock -x -w 60 9 || { echo '另一个 M2 任务仍在运行。' >&2; exit 1; }
else
    mkdir -- "$OUTPUT_DIR/.m2-writer" || { echo 'M2 输出目录已锁定。' >&2; exit 1; }
    fallback_lock="$OUTPUT_DIR/.m2-writer"
fi
run_time="$(date +%s)"
report_day="$(date -d "@$run_time" +%F)"
# 单独记录日志采集失败，仍然发布本次可以生成的报表。
history_rc=0
bash "$ROOT_DIR/tools/m2_history.sh" "$OUTPUT_DIR" "$run_time" || history_rc=$?
if [[ ! -r "$LOG_FILE" ]]; then
    printf '无法读取日志文件：%s\n' "$LOG_FILE" >&2
    exit 1
fi
trap 'printf "日志分析失败，见上方错误。\n" >&2' ERR
NORMALIZED_FILE="$TEMP_DIR/requests.tsv"

awk -F '[[:space:]]+' '
    BEGIN {
        split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec", names, " ")
        for (i = 1; i <= 12; i++) months[names[i]] = sprintf("%02d", i)
    }
    NF >= 9 && $9 ~ /^[0-9][0-9][0-9]$/ {
        timestamp = $4
        sub(/^\[/, "", timestamp)
        split(timestamp, date_parts, ":")
        if (date_parts[2] !~ /^(0[0-9]|1[0-9]|2[0-3])$/) next
        if ($6 !~ /^"[A-Z]+$/ || $8 !~ /^HTTP\/[0-9.]+"/) next
        path = $7
        sub(/\?.*$/, "", path)
        split(date_parts[1], calendar, "/")
        if (calendar[1] !~ /^[0-9][0-9]$/ || !(calendar[2] in months) ||
            calendar[3] !~ /^[0-9][0-9][0-9][0-9]$/) next
        hour_key = calendar[3] "-" months[calendar[2]] "-" calendar[1] "T" date_parts[2]
        printf "%s\t%s\t%s\t%s\t%s %s:00\n", $1, $9, path, hour_key, date_parts[1], date_parts[2]
    }
' "$LOG_FILE" > "$NORMALIZED_FILE"

TOTAL_REQUESTS="$(wc -l < "$NORMALIZED_FILE" | tr -d '[:space:]')"
if [[ "$TOTAL_REQUESTS" == 0 ]]; then
    printf '日志中没有找到有效的 Nginx combined 格式请求记录。\n' >&2
    exit 1
fi

UNIQUE_IPS="$(awk -F '\t' '{print $1}' "$NORMALIZED_FILE" | sort -u | wc -l | tr -d '[:space:]')"
TOTAL_5XX="$(awk -F '\t' '$2 ~ /^5/ {count++} END {print count+0}' "$NORMALIZED_FILE")"

awk -F '\t' '{print $3}' "$NORMALIZED_FILE" | sort | uniq -c | sort -nr > "$TEMP_DIR/top_urls.txt"
awk -F '\t' '{print $2}' "$NORMALIZED_FILE" | sort | uniq -c | awk '{print $2 "\t" $1}' | sort -n -k1,1 > "$TEMP_DIR/statuses.tsv"
awk -F '\t' '$2 ~ /^5/ {print $2 "\t" $3}' "$NORMALIZED_FILE" | sort | uniq -c | sort -nr > "$TEMP_DIR/errors.txt"
# 按年月日和小时分组排序，输出时保留日志中的日期格式。
awk -F '\t' '
    { counts[$4]++; labels[$4] = $5 }
    END {
        for (hour in counts) printf "%s\t%d %s\n", hour, counts[hour], labels[hour]
    }
' "$NORMALIZED_FILE" | sort | cut -f2- > "$TEMP_DIR/hours.txt"

GENERATED_AT="$(date -d "@$run_time" '+%Y-%m-%d %H:%M:%S %Z')"
LOG_LABEL="${LOG_FILE#"$ROOT_DIR"/}"
if [[ "$LOG_LABEL" == "$LOG_FILE" ]]; then
    LOG_LABEL="$LOG_FILE"
fi

csv_row() {
    local value
    local first=1
    for value in "$@"; do
        value="${value//\"/\"\"}"
        if ((first == 0)); then
            printf ','
        fi
        printf '"%s"' "$value"
        first=0
    done
    printf '\n'
}

html_escape() {
    printf '%s' "$1" | sed -e 's/\&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' -e "s/'/\&#39;/g"
}

REPORT_FILE="$TEMP_DIR/report.md"
CSV_FILE="$TEMP_DIR/summary.csv"
HTML_FILE="$TEMP_DIR/index.html"

{
    printf '# Nginx 访问日志分析报告\n\n'
    printf -- '- 生成时间：%s\n' "$GENERATED_AT"
    printf -- '- 日志文件：`%s`\n' "$LOG_LABEL"
    printf -- '- 有效请求：%s\n' "$TOTAL_REQUESTS"
    printf -- '- 独立 IP：%s\n' "$UNIQUE_IPS"
    printf -- '- 5xx 请求：%s\n\n' "$TOTAL_5XX"
    printf '## TOP %s 页面\n\n| 请求数 | 页面路径 |\n|---:|---|\n' "$TOP_COUNT"
    printed=0
    while IFS= read -r row; do
        read -r count path <<< "$row"
        printf '| %s | `%s` |\n' "$count" "$path"
        ((printed += 1))
        ((printed >= TOP_COUNT)) && break
    done < "$TEMP_DIR/top_urls.txt"
    printf '\n## 状态码分布\n\n| 状态码 | 请求数 |\n|---:|---:|\n'
    while IFS=$'\t' read -r status count; do
        printf '| %s | %s |\n' "$status" "$count"
    done < "$TEMP_DIR/statuses.tsv"
    printf '\n## 5xx 错误路径\n\n| 请求数 | 状态码 | 页面路径 |\n|---:|---:|---|\n'
    while IFS= read -r row; do
        read -r count status path <<< "$row"
        printf '| %s | %s | `%s` |\n' "$count" "$status" "$path"
    done < "$TEMP_DIR/errors.txt"
    if [[ ! -s "$TEMP_DIR/errors.txt" ]]; then
        printf '| 0 | — | 无 |\n'
    fi
    printf '\n## 按小时统计\n\n| 时间 | 请求数 |\n|---|---:|\n'
    while IFS= read -r row; do
        read -r count hour <<< "$row"
        printf '| %s | %s |\n' "$hour" "$count"
    done < "$TEMP_DIR/hours.txt"
} > "$REPORT_FILE"

{
    printf '\357\273\277'
    csv_row '类型' '项目' '数值'
    csv_row '汇总' '总请求数' "$TOTAL_REQUESTS"
    csv_row '汇总' '独立 IP 数' "$UNIQUE_IPS"
    csv_row '汇总' '5xx 请求数' "$TOTAL_5XX"
    printed=0
    while IFS= read -r row; do
        read -r count path <<< "$row"
        csv_row 'TOP 页面' "$path" "$count"
        ((printed += 1))
        ((printed >= TOP_COUNT)) && break
    done < "$TEMP_DIR/top_urls.txt"
    while IFS=$'\t' read -r status count; do
        csv_row '状态码' "$status" "$count"
    done < "$TEMP_DIR/statuses.tsv"
    while IFS= read -r row; do
        read -r count status path <<< "$row"
        csv_row '5xx 路径' "$status $path" "$count"
    done < "$TEMP_DIR/errors.txt"
    while IFS= read -r row; do
        read -r count hour <<< "$row"
        csv_row '小时趋势' "$hour" "$count"
    done < "$TEMP_DIR/hours.txt"
} > "$CSV_FILE"

ERROR_RATE="$(awk -v errors="$TOTAL_5XX" -v total="$TOTAL_REQUESTS" 'BEGIN {printf "%.2f%%", 100 * errors / total}')"
# 小时已经按时间顺序排列，访问量并列时选最早的小时。
read -r peak_count peak_hour <<< "$(awk 'NR == 1 || $1 > max {max = $1; row = $0} END {print row}' "$TEMP_DIR/hours.txt")"
peak_time="${peak_hour##* }"

{
    cat <<'HTML_HEAD'
<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Logops 访问日志报告</title>
  <style>
    :root { color-scheme: light; font-family: Inter, "Microsoft YaHei", sans-serif; background: #f3f6fa; color: #17243a; }
    body { max-width: 1080px; margin: 40px auto; padding: 0 22px 48px; }
    header { display:flex; justify-content:space-between; align-items:end; gap:20px; margin-bottom:28px; }
    h1 { margin:0; font-size:clamp(1.7rem,4vw,2.5rem); letter-spacing:-.03em; }
    header p, .muted { color:#62718a; }
    a { color:#175cd3; text-decoration:none; } a:hover { text-decoration:underline; }
    .links { display:flex; gap:18px; white-space:nowrap; }
    .cards { display:grid; grid-template-columns:repeat(3,minmax(0,1fr)); gap:14px; margin:24px 0; }
    .card, section { background:white; border:1px solid #e2e8f0; border-radius:14px; padding:20px; box-shadow:0 5px 18px #16345b0a; }
    .label { color:#62718a; font-size:.9rem; } .value { display:block; font-size:2rem; font-weight:700; margin-top:8px; }
    .grid { display:grid; grid-template-columns:1fr 1fr; gap:16px; }
    h2 { margin:0 0 14px; font-size:1.1rem; }
    table { width:100%; border-collapse:collapse; } th,td { text-align:left; padding:9px 7px; border-bottom:1px solid #edf1f5; }
    th { color:#62718a; font-size:.85rem; font-weight:600; } td:last-child, th:last-child { text-align:right; }
    .error-rate { display:block; margin-top:6px; color:#62718a; font-size:.85rem; }
    .hour-section { min-width:0; }
    .hour-peak { margin:0 0 12px; color:#294c75; font-size:.9rem; }
    .hour-chart { display:flex; gap:8px; margin-bottom:12px; padding:2px 2px 10px; overflow-x:auto; }
    .hour-column { flex:1 0 72px; text-align:center; font-size:.75rem; }
    .hour-count { font-variant-numeric:tabular-nums; }
    .hour-track { display:flex; align-items:flex-end; justify-content:center; height:92px; border-bottom:1px solid #d6e1ee; }
    .hour-bar { width:65%; height:calc(100% * var(--count) / var(--peak)); min-height:2px; background:#a5bdeb; border-radius:4px 4px 0 0; }
    .hour-column.peak .hour-bar { background:#175cd3; }
    .hour-time { display:block; margin-top:5px; color:#53647b; }
    footer { margin-top:22px; color:#62718a; font-size:.9rem; }
    @media(max-width:720px) { body { margin-top:24px; } header { align-items:start; flex-direction:column; } .cards { grid-template-columns:1fr; } .grid { grid-template-columns:1fr; } }
  </style>
</head>
<body>
HTML_HEAD
    printf '  <header><div><h1>Logops 访问日志报告</h1><p class="muted">生成时间：%s</p></div><nav class="links"><a href="report.md">查看 Markdown</a><a href="summary.csv">下载 CSV</a></nav></header>\n' "$(html_escape "$GENERATED_AT")"
    printf '  <div class="cards"><div class="card"><span class="label">总请求数</span><strong class="value">%s</strong></div><div class="card"><span class="label">独立 IP</span><strong class="value">%s</strong></div><div class="card"><span class="label">5xx 请求</span><strong class="value">%s</strong><span class="error-rate">5xx 错误率 %s</span></div></div>\n' "$TOTAL_REQUESTS" "$UNIQUE_IPS" "$TOTAL_5XX" "$ERROR_RATE"
    printf '  <div class="grid"><section><h2>TOP %s 页面</h2><table><thead><tr><th>页面路径</th><th>请求数</th></tr></thead><tbody>\n' "$TOP_COUNT"
    printed=0
    while IFS= read -r row; do
        read -r count path <<< "$row"
        printf '<tr><td>%s</td><td>%s</td></tr>\n' "$(html_escape "$path")" "$count"
        ((printed += 1))
        ((printed >= TOP_COUNT)) && break
    done < "$TEMP_DIR/top_urls.txt"
    printf '  </tbody></table></section><section><h2>状态码分布</h2><table><thead><tr><th>状态码</th><th>请求数</th></tr></thead><tbody>\n'
    while IFS=$'\t' read -r status count; do
        printf '<tr><td>%s</td><td>%s</td></tr>\n' "$status" "$count"
    done < "$TEMP_DIR/statuses.tsv"
    printf '  </tbody></table></section><section class="hour-section"><h2>按小时统计</h2>\n'
    printf '<p class="hour-peak">高峰时段 %s–%s · %s 次请求</p>\n' "$(html_escape "$peak_hour")" "${peak_time%:00}:59" "$peak_count"
    printf '<div class="hour-chart" role="region" aria-label="小时访问量柱状图" tabindex="0" style="--peak:%s">\n' "$peak_count"
    while IFS= read -r row; do
        read -r count hour <<< "$row"
        peak_class=''
        if [[ "$hour" == "$peak_hour" ]]; then
            peak_class=' peak'
        fi
        printf '<div class="hour-column%s" style="--count:%s"><strong class="hour-count">%s</strong><div class="hour-track" aria-hidden="true"><div class="hour-bar"></div></div><span class="hour-time">%s</span></div>\n' "$peak_class" "$count" "$count" "$(html_escape "$hour")"
    done < "$TEMP_DIR/hours.txt"
    printf '</div><table><thead><tr><th>时间</th><th>请求数</th></tr></thead><tbody>\n'
    while IFS= read -r row; do
        read -r count hour <<< "$row"
        printf '<tr><td>%s</td><td>%s</td></tr>\n' "$(html_escape "$hour")" "$count"
    done < "$TEMP_DIR/hours.txt"
    printf '  </tbody></table></section><section><h2>5xx 错误路径</h2><table><thead><tr><th>状态码与路径</th><th>请求数</th></tr></thead><tbody>\n'
    while IFS= read -r row; do
        read -r count status path <<< "$row"
        printf '<tr><td>%s %s</td><td>%s</td></tr>\n' "$status" "$(html_escape "$path")" "$count"
    done < "$TEMP_DIR/errors.txt"
    if [[ ! -s "$TEMP_DIR/errors.txt" ]]; then
        printf '<tr><td>无</td><td>0</td></tr>\n'
    fi
    printf '  </tbody></table></section></div><footer>日志文件：%s</footer></body></html>\n' "$(html_escape "${LOG_LABEL##*/}")"
} > "$HTML_FILE"

chmod 644 "$REPORT_FILE" "$CSV_FILE" "$HTML_FILE"
history="$OUTPUT_DIR/history"
snapshot="$history/$report_day"
if [[ -L "$history" || -L "$snapshot" ]]; then
    echo "报告归档路径不能是符号链接：$snapshot" >&2
    exit 1
fi
mkdir -p -- "$snapshot" "$TEMP_DIR/snapshot"
cp -- "$REPORT_FILE" "$CSV_FILE" "$HTML_FILE" "$TEMP_DIR/snapshot/"
for name in report.md summary.csv index.html; do
    mv -fT -- "$TEMP_DIR/snapshot/$name" "$snapshot/$name"
    mv -fT -- "$TEMP_DIR/$name" "$OUTPUT_DIR/$name"
done
printf '分析完成。有效请求 %s，独立 IP %s，5xx 请求 %s。\n' "$TOTAL_REQUESTS" "$UNIQUE_IPS" "$TOTAL_5XX"
printf '已在 %s 生成 report.md、summary.csv 和 index.html。\n' "$OUTPUT_DIR"
printf '本次报告归档：%s\n' "$snapshot"
exit "$history_rc"
