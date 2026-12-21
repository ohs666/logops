#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

usage() {
    cat <<'USAGE'
用法：./init.sh [--refresh-auth] [--help]

初始化 logops 目录、环境变量、演示日志和 Nginx 登录口令文件。
重复运行不会覆盖已有 .env 或 data/logs/access.log。
--refresh-auth  根据当前 .env 重新生成 Nginx 登录口令文件
USAGE
}

REFRESH_AUTH=0
while (($# > 0)); do
    case "$1" in
        --refresh-auth)
            REFRESH_AUTH=1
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

for required_command in bash awk sed grep sort curl openssl docker flock gzip sha256sum ss; do
    if ! command -v "$required_command" >/dev/null 2>&1; then
        printf '缺少依赖：%s\n' "$required_command" >&2
        exit 1
    fi
done

if ! docker compose version >/dev/null 2>&1; then
    printf '未检测到 Docker Compose v2，请安装 Docker Compose 插件。\n' >&2
    exit 1
fi

mkdir -p data/logs out conf var

# 配置升级与首次初始化使用同一把锁，保留旧部署中的账号、口令及端口。
exec 8>var/init.lock
flock -x -w 30 8

GENERATED_PASSWORD=0
# 首次初始化时生成配置，重复执行时保留已有配置。
if [[ ! -f .env ]]; then
    umask 077
    WEB_PASSWORD_VALUE="$(openssl rand -hex 16)"
    ENV_TEMP="$(mktemp .env.XXXXXX)"
    trap 'rm -f -- "$ENV_TEMP"' EXIT
    DB_PASSWORD_VALUE="$(openssl rand -hex 24)"
    sed -e "s/^WEB_PASSWORD=CHANGE_ME$/WEB_PASSWORD=${WEB_PASSWORD_VALUE}/" \
        -e "s/^DB_PASSWORD=CHANGE_ME$/DB_PASSWORD=${DB_PASSWORD_VALUE}/" .env.example > "$ENV_TEMP"
    if ln "$ENV_TEMP" .env 2>/dev/null; then
        GENERATED_PASSWORD=1
    elif [[ ! -f .env ]]; then
        printf '无法创建 .env。\n' >&2
        exit 1
    fi
    rm -f -- "$ENV_TEMP"
    trap - EXIT
    umask 022
fi

if ! grep -q '^DB_PASSWORD=' .env; then
    printf '\nDB_PASSWORD=%s\n' "$(openssl rand -hex 24)" >> .env
fi
for setting in DB_NAME=logops DB_USER=logops 'BACKUP_SCHEDULE="30 1 * * *"'; do
    if ! grep -q "^${setting%%=*}=" .env; then
        printf '%s\n' "$setting" >> .env
    fi
done
chmod 600 .env

set -a
# .env is generated from the project template and contains shell-compatible values.
source .env
set +a

if [[ ! "${WEB_USER:-}" =~ ^[a-zA-Z0-9._-]+$ || -z "${WEB_PASSWORD:-}" || "$WEB_PASSWORD" == CHANGE_ME ]]; then
    printf '.env 需要有效的 WEB_USER 和 WEB_PASSWORD。\n' >&2
    exit 1
fi
if [[ ! "${WEB_PORT:-}" =~ ^[1-9][0-9]{0,4}$ ]] || ((WEB_PORT > 65535)); then
    printf 'WEB_PORT 必须是 1 到 65535 之间的端口号。\n' >&2
    exit 1
fi
if [[ ! "${CONTAINER_UID:-}" =~ ^[1-9][0-9]{0,8}$ || ! "${CONTAINER_GID:-}" =~ ^[1-9][0-9]{0,8}$ ]]; then
    printf 'CONTAINER_UID 和 CONTAINER_GID 必须为非零数字。\n' >&2
    exit 1
fi
if [[ ! "$DB_NAME" =~ ^[a-z][a-z0-9_]{0,47}$ || ! "$DB_USER" =~ ^[a-z][a-z0-9_]{0,47}$ || -z "$DB_PASSWORD" || "$DB_PASSWORD" == CHANGE_ME ]]; then
    printf '.env 需要有效的 DB_NAME、DB_USER 和 DB_PASSWORD。\n' >&2
    exit 1
fi
if [[ ! -f data/logs/access.log ]]; then
    bash tools/generate_sample_log.sh --output data/logs/access.log --lines 100000
    printf '已生成 100000 行合成演示日志。\n'
fi

if [[ ! -f conf/.htpasswd || "$REFRESH_AUTH" == 1 ]]; then
    PASSWORD_HASH="$(printf '%s\n' "$WEB_PASSWORD" | openssl passwd -apr1 -stdin)"
    AUTH_TEMP="$(mktemp conf/.htpasswd.XXXXXX)"
    trap 'rm -f -- "$AUTH_TEMP"' EXIT
    printf '%s:%s\n' "$WEB_USER" "$PASSWORD_HASH" > "$AUTH_TEMP"
    chmod 644 "$AUTH_TEMP"
    mv -f -- "$AUTH_TEMP" conf/.htpasswd
    trap - EXIT
fi

if [[ ! -w data/logs || ! -w out ]]; then
    printf '当前用户需要对 data/logs 和 out 目录有写权限。\n' >&2
    exit 1
fi

if ((GENERATED_PASSWORD == 1)); then
    printf '初始化完成。登录用户名为 %s，随机口令已写入 .env。\n' "$WEB_USER"
else
    printf '.env 已存在，跳过。初始化完成。\n'
fi
printf '网页端口为 %s。运行 ./deploy.sh 启动服务。\n' "$WEB_PORT"
