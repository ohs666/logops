#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT_DIR"
if (($#)); then
    if (($# == 1)) && [[ "$1" == --help || "$1" == -h ]]; then
        printf '%s\n' '用法：bash tools/compare_images.sh [--help]' '比较标准 Nginx、Alpine Nginx 与当前多阶段镜像，记录镜像元数据大小及导出根文件系统大小。'
        exit 0
    fi
    exit 2
fi
[[ -f .env ]] || { echo '请先运行 ./init.sh。' >&2; exit 1; }
set -a
source .env
set +a
mkdir -p var
work="$(mktemp -d "$ROOT_DIR/var/.image-compare.XXXXXX")"
container=''
cleanup() {
    if [[ -n "$container" ]]; then docker rm "$container" >/dev/null; fi
    rm -rf -- "$work"
}
trap cleanup EXIT
printf 'image,image_id,inspect_bytes,rootfs_tar_bytes,rootfs_MiB\n' > "$work/sizes.csv"
for image in nginx:1.28-bookworm nginx:1.28-alpine "${LOGOPS_IMAGE:-logops-web:1.0}"; do
    if ! docker image inspect "$image" >/dev/null 2>&1; then docker pull "$image"; fi
    id="$(docker image inspect "$image" --format '{{.Id}}')"
    size="$(docker image inspect "$image" --format '{{.Size}}')"
    container="$(docker create --entrypoint /usr/sbin/nginx "$image" -v)"
    rootfs="$(docker export "$container" | wc -c | tr -d '[:space:]')"
    docker rm "$container" >/dev/null
    container=''
    mib="$(awk -v bytes="$rootfs" 'BEGIN {printf "%.2f", bytes/1048576}')"
    printf '%s,%s,%s,%s,%s\n' "$image" "$id" "$size" "$rootfs" "$mib" >> "$work/sizes.csv"
done
optimized="$(tail -n 1 "$work/sizes.csv" | cut -d, -f4)"
((optimized < 100000000)) || { echo '最终镜像根文件系统超过 100 MB。' >&2; exit 1; }
mv -- "$work/sizes.csv" var/image-sizes.csv
printf '测量时间 %s\n' "$(date -u +%FT%TZ)" | tee var/image-sizes.txt
cat var/image-sizes.csv | tee -a var/image-sizes.txt
printf '%s\n' 'inspect_bytes 为当前 Docker 引擎返回的 .Size，rootfs_tar_bytes 为 docker export 的同口径字节数。' | tee -a var/image-sizes.txt
