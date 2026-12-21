#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

usage() {
    cat <<'USAGE'
用法：./deploy.sh [--help]

构建 Nginx 镜像、启动 Compose 服务、等待健康检查并生成日志报告。
构建前检查宿主机 TCP 端口，停止占用端口的其他容器、系统服务或普通进程。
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

if [[ ! -f .env || ! -f conf/.htpasswd ]]; then
    printf '初始化文件不完整，请先运行 ./init.sh。\n' >&2
    exit 1
fi
set -a
source .env
set +a
mkdir -p var
exec 6>var/deploy.lock
flock -x -w 120 6 || { echo '另一个部署任务仍在运行。' >&2; exit 1; }

ROLLBACK_ACTIVE=0
PREVIOUS_IMAGE=""
ROLLBACK_TAG=""
ACTIVE_STEP="验证 Compose 配置"
rollback_after_failure() {
    local status="$?"
    if ((status != 0)); then
        printf '部署失败，阶段为%s。\n' "$ACTIVE_STEP" >&2
        if [[ -n "$ROLLBACK_TAG" ]]; then
            if docker image tag "$ROLLBACK_TAG" "${LOGOPS_IMAGE:-logops-web:1.0}"; then
                if ((ROLLBACK_ACTIVE == 1)); then
                    if docker compose up -d --no-build --force-recreate --wait --wait-timeout 60 web; then
                        printf '已恢复部署前的镜像和 web 服务。\n' >&2
                    else
                        printf '恢复原 web 服务失败。\n' >&2
                    fi
                fi
            else
                printf '恢复原镜像标签失败。\n' >&2
            fi
        elif ((ROLLBACK_ACTIVE == 1)); then
            if docker compose rm -sf web; then
                printf '已清理本次创建的 web 服务。\n' >&2
            else
                printf '清理本次服务失败。\n' >&2
            fi
        fi
    fi
    if [[ -n "$ROLLBACK_TAG" ]]; then docker image rm "$ROLLBACK_TAG" >/dev/null || true; fi
}
trap rollback_after_failure EXIT

docker compose config --quiet
PREVIOUS_CONTAINER="$(docker compose ps --status running -q web)"

ACTIVE_STEP="检查宿主机端口"
WEB_PORT="${WEB_PORT:-8080}"
if [[ ! "$WEB_PORT" =~ ^[1-9][0-9]{0,4}$ ]] || ((WEB_PORT > 65535)); then
    printf 'WEB_PORT 必须是 1 到 65535 之间的端口号。\n' >&2
    exit 2
fi
command -v ss >/dev/null || { printf '缺少 ss，请安装 iproute2。\n' >&2; exit 1; }
bash "$ROOT_DIR/tools/release_port.sh" "$WEB_PORT" "$PREVIOUS_CONTAINER"

if [[ -n "$PREVIOUS_CONTAINER" ]]; then
    PREVIOUS_IMAGE="$(docker inspect --format '{{.Image}}' "$PREVIOUS_CONTAINER")"
    # 独立标签使旧镜像在新构建替换正式标签后仍可用于回滚。
    ROLLBACK_TAG="logops-rollback:$(date +%s%N)-$$"
    docker image tag "$PREVIOUS_IMAGE" "$ROLLBACK_TAG"
fi
ACTIVE_STEP="构建镜像"
printf '[1/4] 构建 Nginx 镜像。\n'
docker compose build web

ACTIVE_STEP="启动服务"
printf '[2/4] 启动数据库与 Nginx 服务。\n'
docker compose up -d --wait --wait-timeout 90 db
bash ./database.sh init
bash ./archive.sh
ROLLBACK_ACTIVE=1
docker compose up -d --force-recreate web

ACTIVE_STEP="等待健康检查"
printf '[3/4] 等待健康检查通过。\n'
CONTAINER_ID="$(docker compose ps -q web)"
if [[ -z "$CONTAINER_ID" ]]; then
    printf 'Compose 没有返回 web 容器 ID。\n' >&2
    exit 1
fi

HEALTHY=0
for ((attempt = 0; attempt < 30; attempt++)); do
    HEALTH_STATE="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}missing{{end}}' "$CONTAINER_ID")"
    if [[ "$HEALTH_STATE" == healthy ]]; then
        HEALTHY=1
        break
    fi
    if [[ "$HEALTH_STATE" == unhealthy ]]; then
        docker compose logs --tail 80 web >&2
        printf 'Nginx 健康检查返回 unhealthy。\n' >&2
        exit 1
    fi
    sleep 2
done
if ((HEALTHY == 0)); then
    docker compose ps >&2
    docker compose logs --tail 80 web >&2
    printf '等待 60 秒后仍未通过健康检查。\n' >&2
    exit 1
fi
curl -fsS --max-time 5 "http://127.0.0.1:$WEB_PORT/healthz" >/dev/null

ACTIVE_STEP="生成报告并验证页面"
printf '[4/4] 生成日志报告。\n'
bash ./analyze.sh --log data/logs/access.log --top 10 --out out
bash ./database.sh record
curl -fsS --max-time 5 -u "$WEB_USER:$WEB_PASSWORD" "http://127.0.0.1:$WEB_PORT/" >/dev/null
ROLLBACK_ACTIVE=0

printf '\n部署完成。\n'
printf '访问地址：http://服务器公网 IP:%s/\n' "$WEB_PORT"
printf '登录用户名：%s\n' "$WEB_USER"
printf '登录口令保存在项目 .env 文件中。\n'
printf '本机健康检查：http://127.0.0.1:%s/healthz\n' "$WEB_PORT"
