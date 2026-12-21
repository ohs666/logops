#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

./init.sh
env_before="$(sha256sum .env)"
log_before="$(sha256sum data/logs/access.log)"
./init.sh
[[ "$env_before" == "$(sha256sum .env)" ]]
[[ "$log_before" == "$(sha256sum data/logs/access.log)" ]]
# 模拟从旧版 .env 升级，原有 Web 配置保留，新增数据库配置只生成一次。
web_config="$(grep '^WEB_' .env | sha256sum)"
sed -i '/^DB_/d; /^BACKUP_SCHEDULE=/d' .env
./init.sh
[[ "$web_config" == "$(grep '^WEB_' .env | sha256sum)" ]]
upgraded_env="$(sha256sum .env)"
./init.sh
[[ "$upgraded_env" == "$(sha256sum .env)" ]]
source .env
original_cron="$(mktemp)"
had_cron=0
if crontab -l > "$original_cron" 2>/dev/null; then had_cron=1; fi
port_blocker=''

cleanup() {
    local result="$?"
    if ((result != 0)); then
        docker compose ps -a >&2 || true
        docker compose logs --tail 50 web >&2 || true
    fi
    if [[ -n "$port_blocker" ]]; then docker rm -f "$port_blocker" >/dev/null || true; fi
    docker compose down -v
    if ((had_cron)); then crontab "$original_cron"; else crontab -r 2>/dev/null || true; fi
    rm -f -- "$original_cron"
}
trap cleanup EXIT

make build
# 独立容器占用端口时，在构建前退出，并保留该占用容器。
port_blocker="$(docker run -d -p "$WEB_PORT:80" nginx:1.28-alpine)"
port_code=0
./deploy.sh > var/test-port-conflict.log 2>&1 || port_code=$?
[[ "$port_code" == 1 ]]
grep -q "宿主机 TCP 端口 $WEB_PORT 已被占用" var/test-port-conflict.log
if grep -q '\[1/4\]' var/test-port-conflict.log; then exit 1; fi
[[ "$(docker inspect --format '{{.State.Running}}' "$port_blocker")" == true ]]
docker rm -f "$port_blocker" >/dev/null
port_blocker=''
make up
[[ "$(curl -fsS "http://127.0.0.1:$WEB_PORT/healthz")" == healthy ]]
[[ "$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:$WEB_PORT/")" == 401 ]]
for page in / /report.md /summary.csv; do
    curl -fsS -u "$WEB_USER:$WEB_PASSWORD" "http://127.0.0.1:$WEB_PORT$page" > /dev/null
done
[[ "$(docker compose exec -T -i=false web id -u)" != 0 ]]
[[ "$(docker compose exec -T -i=false web whoami)" == logops ]]
docker compose exec -T -i=false web nginx -t
image_size="$(docker image inspect "${LOGOPS_IMAGE:-logops-web:1.0}" --format '{{.Size}}')"
((image_size < 100000000))

# CI shares the runner filesystem. Exercise the healthy branch independently
# from its current usage, then explicitly exercise the disk threshold.
sed -i -e 's/^DISK_THRESHOLD=.*/DISK_THRESHOLD=100/' -e 's/^MEM_THRESHOLD=.*/MEM_THRESHOLD=100/' .env
make check
sed -i 's/^DISK_THRESHOLD=.*/DISK_THRESHOLD=0/' .env
disk_code=0
./check.sh || disk_code="$?"
[[ "$disk_code" == 1 ]]
grep -Fq '超过阈值 0%' var/alert.log
sed -i 's/^DISK_THRESHOLD=.*/DISK_THRESHOLD=100/' .env

./cron.sh install
./cron.sh install
[[ "$(crontab -l | grep -c '^# BEGIN LOGOPS CHECK$')" == 1 ]]
[[ "$(crontab -l | grep -c 'var/cron.log')" == 4 ]]
./cron.sh remove

bash tests/test_optional.sh

# 日志分析失败时，恢复前一个 Web 镜像与服务，输入随后还原。
previous_image="$(docker inspect --format '{{.Image}}' "$(docker compose ps -q web)")"
cp data/logs/access.log var/test-access.log
printf 'invalid log\n' > data/logs/access.log
rollback_code=0
./deploy.sh >var/test-rollback.log 2>&1 || rollback_code=$?
mv var/test-access.log data/logs/access.log
[[ "$rollback_code" == 1 ]]
grep -q '已恢复部署前的镜像和 web 服务' var/test-rollback.log
grep -q '当前由本项目 Web 服务使用' var/test-rollback.log
[[ "$previous_image" == "$(docker inspect --format '{{.Image}}' "$(docker compose ps -q web)")" ]]
docker compose up -d --no-build --wait --wait-timeout 60 web

docker compose stop web
check_code=0
./check.sh || check_code="$?"
[[ "$check_code" == 1 ]]
grep -Fq 'web 容器状态为 exited' var/alert.log

report_before="$(sha256sum out/summary.csv)"
docker compose up -d --force-recreate --wait web
[[ "$report_before" == "$(sha256sum out/summary.csv)" ]]
[[ "$log_before" == "$(sha256sum data/logs/access.log)" ]]
curl -fsS -u "$WEB_USER:$WEB_PASSWORD" "http://127.0.0.1:$WEB_PORT/summary.csv" > /dev/null
docker compose up -d --force-recreate --wait db
./database.sh list | grep -q 100000
printf '部署、巡检和数据保留验收通过。\n'
