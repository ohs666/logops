#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
cd "$ROOT_DIR"
if (($#)); then
    if (($# == 1)) && [[ "$1" == --help || "$1" == -h ]]; then
        printf '%s\n' '用法：./archive.sh [--help]' '按服务器自然日采集容器日志并维护七天归档。当前报告与输入日志继续保存在各自目录。'
        exit 0
    fi
    printf '%s\n' '用法：./archive.sh [--help]' >&2
    exit 2
fi
mkdir -p out
exec 9<out
flock -x -w 60 9
bash tools/m2_history.sh "$ROOT_DIR/out" "$(date +%s)"
printf '七日归档维护完成。\n'
