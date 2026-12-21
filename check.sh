#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

usage() {
    cat <<'USAGE'
用法：./check.sh [--help]

检查项目所在文件系统、内存、Compose 服务与宿主机发布的端口。
发现异常时将记录到 var/alert.log，并以退出码 1 结束。
USAGE
}

while (($# > 0)); do
    case "$1" in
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

if [[ ! -f .env ]]; then
    printf '缺少 .env，请先运行 ./init.sh。\n' >&2
    exit 1
fi
set -a
source .env
set +a

DISK_LIMIT="${DISK_THRESHOLD:-80}"
MEMORY_LIMIT="${MEM_THRESHOLD:-90}"
mkdir -p var
FAILURES=0
ALERT_FILE="$ROOT_DIR/var/alert.log"
#将异常信息同时输出到终端和告警文件，并标记巡检失败。
report_failure() {
    local message="$1"
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')" "$message" | tee -a "$ALERT_FILE" >&2
    FAILURES=1
}

trap 'report_failure "巡检命令执行失败，见上方错误"; exit 1' ERR
for threshold in "$DISK_LIMIT" "$MEMORY_LIMIT"; do
    if [[ ! "$threshold" =~ ^(0|[1-9][0-9]?|100)$ ]]; then
        report_failure '磁盘和内存阈值必须是 0 到 100 的整数'
        exit 1
    fi
done
DISK_USAGE="$(LC_ALL=C df -P "$ROOT_DIR" | awk 'NR == 2 {gsub(/%/, "", $5); print $5}')"
MEMORY_USAGE="$(LC_ALL=C free -b | awk '/^Mem:/ && $2 > 0 {printf "%d", ($2 - $NF) * 100 / $2}')"
if [[ ! "$DISK_USAGE" =~ ^[0-9]+$ || ! "$MEMORY_USAGE" =~ ^[0-9]+$ ]]; then
    report_failure '无法读取磁盘或内存使用率'
    exit 1
fi
printf '磁盘使用率 %s%%，阈值 %s%%。\n' "$DISK_USAGE" "$DISK_LIMIT"
printf '内存使用率 %s%%，阈值 %s%%。\n' "$MEMORY_USAGE" "$MEMORY_LIMIT"

if ((DISK_USAGE > DISK_LIMIT)); then
    report_failure "磁盘使用率 ${DISK_USAGE}% 超过阈值 ${DISK_LIMIT}%"
fi
if ((MEMORY_USAGE > MEMORY_LIMIT)); then
    report_failure "内存使用率 ${MEMORY_USAGE}% 超过阈值 ${MEMORY_LIMIT}%"
fi

DB_CONTAINER="$(docker compose ps -a -q db)"
if [[ -z "$DB_CONTAINER" ]]; then
    report_failure 'db 容器未创建或未运行'
elif [[ "$(docker inspect --format '{{.State.Status}}/{{if .State.Health}}{{.State.Health.Status}}{{else}}missing{{end}}' "$DB_CONTAINER")" != running/healthy ]]; then
    report_failure 'db 容器未达到 running/healthy 状态'
else
    printf 'db 容器运行正常，健康状态 healthy。\n'
fi

CONTAINER_ID="$(docker compose ps -a -q web)"
if [[ -z "$CONTAINER_ID" ]]; then
    report_failure 'web 容器未创建或未运行'
else
    CONTAINER_STATE="$(docker inspect --format '{{.State.Status}}' "$CONTAINER_ID")"
    HEALTH_STATE="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}missing{{end}}' "$CONTAINER_ID")"
    if [[ "$CONTAINER_STATE" != running ]]; then
        report_failure "web 容器状态为 ${CONTAINER_STATE}"
    elif [[ "$HEALTH_STATE" != healthy ]]; then
        report_failure "web 容器健康状态为 ${HEALTH_STATE}"
    elif ! curl -fsS --max-time 5 "http://127.0.0.1:${WEB_PORT:-8080}/healthz" >/dev/null; then
        report_failure "宿主机端口 ${WEB_PORT:-8080} 的健康检查请求失败"
    else
        printf 'web 容器运行正常，健康状态 healthy。\n'
    fi
fi

if ((FAILURES != 0)); then
    exit 1
fi
printf '巡检通过。\n'
