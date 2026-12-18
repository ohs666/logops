#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT_FILE="$ROOT_DIR/data/logs/access.log"
LINE_COUNT=100000

usage() {
    cat <<'USAGE'
用法：tools/generate_sample_log.sh [--output 文件] [--lines 数量] [--help]

生成使用保留文档 IP 地址的合成 Nginx combined 格式日志。
USAGE
}

while (($# > 0)); do
    case "$1" in
        --output)
            (($# >= 2)) || { usage >&2; exit 2; }
            OUTPUT_FILE="$2"
            shift
            ;;
        --lines)
            (($# >= 2)) || { usage >&2; exit 2; }
            LINE_COUNT="$2"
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

if [[ ! "$LINE_COUNT" =~ ^[1-9][0-9]*$ ]]; then
    printf '日志行数必须是正整数。\n' >&2
    exit 2
fi

if [[ "$OUTPUT_FILE" != /* ]]; then
    OUTPUT_FILE="$ROOT_DIR/$OUTPUT_FILE"
fi
mkdir -p "$(dirname -- "$OUTPUT_FILE")"
LOG_DATE="$(LC_ALL=C date -u +'%d/%b/%Y')"

awk -v lines="$LINE_COUNT" -v log_date="$LOG_DATE" '
BEGIN {
    paths[1] = "/"
    paths[2] = "/docs"
    paths[3] = "/docs/install"
    paths[4] = "/docs/faq"
    paths[5] = "/about"
    paths[6] = "/login"
    paths[7] = "/reports"
    paths[8] = "/api/status"
    paths[9] = "/assets/app.css"
    paths[10] = "/assets/app.js"
    paths[11] = "/docs"
    paths[12] = "/"
    statuses[1] = "200"
    statuses[2] = "200"
    statuses[3] = "200"
    statuses[4] = "200"
    statuses[5] = "200"
    statuses[6] = "200"
    statuses[7] = "200"
    statuses[8] = "301"
    statuses[9] = "404"
    statuses[10] = "500"
    statuses[11] = "502"
    prefixes[1] = "192.0.2."
    prefixes[2] = "198.51.100."
    prefixes[3] = "203.0.113."
    hour_span = int(lines / 12)
    if (hour_span < 1) hour_span = 1
    for (i = 1; i <= lines; i++) {
        ip_number = (i * 37) % 240 + 1
        prefix_number = int((ip_number - 1) / 80) + 1
        ip_last = (ip_number - 1) % 80 + 1
        ip = prefixes[prefix_number] ip_last
        path_index = ((i - 1) % 12) + 1
        status_index = ((i - 1) % 11) + 1
        hour = 8 + (int((i - 1) / hour_span) % 12)
        minute = (i * 7) % 60
        second = (i * 13) % 60
        bytes_sent = 350 + ((i * 29) % 2600)
        printf "%s - - [%s:%02d:%02d:%02d +0000] \"GET %s HTTP/1.1\" %s %d \"-\" \"logops-demo/1.0\"\n", \
            ip, log_date, hour, minute, second, paths[path_index], statuses[status_index], bytes_sent
    }
}' > "$OUTPUT_FILE"

printf '已写入 %s 行合成日志到 %s\n' "$LINE_COUNT" "$OUTPUT_FILE"
