#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

usage() {
    cat <<'USAGE'
用法：./cron.sh install|remove|show [--help]

install  安装巡检、七日归档、日报入库和全量备份，时间由 .env 配置
remove   仅移除 logops 管理的 cron 项
show     显示当前用户的 crontab
USAGE
}

if (($# == 0)); then
    usage >&2
    exit 2
fi
ACTION="$1"
shift
if (($# > 0)); then
    if (($# == 1)) && [[ "$1" == --help || "$1" == -h ]]; then
        usage
        exit 0
    fi
    printf '多余参数。\n' >&2
    usage >&2
    exit 2
fi

case "$ACTION" in
    --help|-h)
        usage
        exit 0
        ;;
    show)
        crontab -l
        exit 0
        ;;
    install|remove)
        ;;
    *)
        printf '未知操作：%s\n' "$ACTION" >&2
        usage >&2
        exit 2
        ;;
esac

if [[ ! -f .env ]]; then
    printf '缺少 .env，请先运行 ./init.sh。\n' >&2
    exit 1
fi
set -a
source .env
set +a

CURRENT_CRONTAB="$(mktemp)"
FILTERED_CRONTAB="$(mktemp)"
trap 'rm -f "$CURRENT_CRONTAB" "$FILTERED_CRONTAB"' EXIT
command -v crontab >/dev/null || { printf '缺少 crontab，请安装并启动 cron。\n' >&2; exit 1; }
crontab -l > "$CURRENT_CRONTAB" 2>/dev/null || true
awk '
    /^# BEGIN LOGOPS CHECK$/ {skip = 1; next}
    /^# END LOGOPS CHECK$/ {skip = 0; next}
    skip == 0 {print}
' "$CURRENT_CRONTAB" > "$FILTERED_CRONTAB"

if [[ "$ACTION" == install ]]; then
    mkdir -p var
    CRON_SCHEDULE="${CRON_SCHEDULE:-*/5 * * * *}"
    REPORT_SCHEDULE="${REPORT_SCHEDULE:-10 1 * * *}"
    BACKUP_SCHEDULE="${BACKUP_SCHEDULE:-30 1 * * *}"
    for schedule in "$CRON_SCHEDULE" "$REPORT_SCHEDULE" "$BACKUP_SCHEDULE"; do
        read -r -a CRON_FIELDS <<< "$schedule"
        if ((${#CRON_FIELDS[@]} != 5)) || [[ ! "$schedule" =~ ^[0-9*,/[:blank:]-]+$ ]]; then
            printf '巡检与日报计划须填写五个有效的 cron 时间字段。\n' >&2
            exit 2
        fi
    done
    printf -v QUOTED_ROOT '%q' "$ROOT_DIR"
    QUOTED_ROOT="${QUOTED_ROOT//%/\\%}"
    {
        cat "$FILTERED_CRONTAB"
        printf '# BEGIN LOGOPS CHECK\n'
        printf '%s cd %s && PATH=/usr/local/bin:/usr/bin:/bin /bin/bash check.sh >> var/cron.log 2>&1\n' "$CRON_SCHEDULE" "$QUOTED_ROOT"
        printf '%s cd %s && PATH=/usr/local/bin:/usr/bin:/bin /bin/bash archive.sh >> var/cron.log 2>&1\n' "$CRON_SCHEDULE" "$QUOTED_ROOT"
        printf '%s cd %s && PATH=/usr/local/bin:/usr/bin:/bin /bin/bash -c "bash analyze.sh && bash database.sh record" >> var/cron.log 2>&1\n' "$REPORT_SCHEDULE" "$QUOTED_ROOT"
        printf '%s cd %s && PATH=/usr/local/bin:/usr/bin:/bin /bin/bash database.sh backup >> var/cron.log 2>&1\n' "$BACKUP_SCHEDULE" "$QUOTED_ROOT"
        printf '# END LOGOPS CHECK\n'
    } | crontab -
    printf '已安装四项任务。巡检与归档 %s，日报入库 %s，全量备份 %s。\n' "$CRON_SCHEDULE" "$REPORT_SCHEDULE" "$BACKUP_SCHEDULE"
else
    crontab "$FILTERED_CRONTAB"
    printf '已移除 logops 管理的定时任务。\n'
fi
