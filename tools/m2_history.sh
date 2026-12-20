#!/usr/bin/env bash
# analyze.sh 内部调用；调用方已锁定本次输出目录。
set -Eeuo pipefail
export LC_ALL=C
ROOT_DIR="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
cd "$ROOT_DIR"
output="$1"
now="$2"
today="$(date -d "@$now" +%F)"
cutoff="$(date -d "$today 12:00 6 days ago" +%F)"
history="$output/history"

# 只处理本模块命名的归档文件，其他文件留在原处。
prune_history() {
    local root="$1" kind="$2" dir day file
    [[ ! -L "$root" ]] || { echo "归档根目录不能是符号链接：$root" >&2; return 1; }
    for dir in "$root"/????-??-??; do
        [[ -d "$dir" && ! -L "$dir" ]] || continue
        day="${dir##*/}"
        [[ "$day" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && "$day" < "$cutoff" ]] || continue
        if [[ "$kind" == reports ]]; then
            rm -f -- "$dir"/{index.html,report.md,summary.csv}
        else
            for file in "$dir"/web-*.log; do
                [[ "${file##*/}" =~ ^web-[0-9a-f]{64}\.log$ ]] || continue
                rm -f -- "$file"
            done
        fi
        rmdir --ignore-fail-on-non-empty -- "$dir"
    done
}

prune_history "$history" reports
# 练习用的 --out 只维护自己的报表。默认 out 才维护项目容器日志。
[[ "$output" == "$ROOT_DIR/out" ]] || exit 0
logs="$ROOT_DIR/var/log-archive"
[[ ! -L "$ROOT_DIR/var" ]] || { echo 'var 不能是符号链接。' >&2; exit 1; }
prune_history "$logs" logs
if [[ ! -f .env ]] || ! command -v docker >/dev/null; then
    echo '当前未配置 Docker 部署，仅维护报告和已有归档。' >&2
    exit 0
fi
ids="$(docker compose ps -a -q web)"
if [[ -z "$ids" ]]; then
    echo '当前没有 web 容器可供归档。' >&2
    exit 0
fi

umask 077
mkdir -p -- "$logs"
work="$(mktemp -d "$logs/.capture.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
for id in $ids; do
    [[ "$id" =~ ^[0-9a-f]{64}$ ]] || { echo "无效容器 ID：$id" >&2; exit 1; }
    for age in 6 5 4 3 2 1 0; do
        day="$(date -d "$today 12:00 $age days ago" +%F)"
        start="$(date -d "$day 00:00" +%s)"
        next_day="$(date -d "$day 12:00 tomorrow" +%F)"
        end="$(date -d "$next_day 00:00" +%s)"
        ((end <= now)) || end="$now"
        dir="$logs/$day"
        file="$dir/web-$id.log"
        [[ ! -L "$dir" && ! -L "$file" ]] || { echo "归档路径不能是符号链接：$file" >&2; exit 1; }
        # 第一行保存下一次采集的起点，与日志正文一起原子替换。
        if [[ -f "$file" ]]; then
            IFS= read -r header < "$file"
            [[ "$header" =~ ^#\ logops-until=([0-9]+)$ ]] || { echo "归档缺少采集进度：$file" >&2; exit 1; }
            start="${BASH_REMATCH[1]}"
        fi
        ((start < end)) || continue
        # 半开区间 [start, end)，午夜的第一条记录归入新的一天。
        if ! docker logs --timestamps --since "$start" --until "$((end-1)).999999999" "$id" > "$work/chunk" 2>&1; then
            cat "$work/chunk" >&2
            echo "读取容器日志失败：$day $id" >&2
            exit 1
        fi
        [[ -s "$work/chunk" || -f "$file" ]] || continue
        mkdir -p -- "$dir"
        {
            printf '# logops-until=%s\n' "$end"
            if [[ -f "$file" ]]; then tail -n +2 -- "$file"; fi
            cat "$work/chunk"
        } > "$work/updated"
        mv -fT -- "$work/updated" "$file"
    done
done
