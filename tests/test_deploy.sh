#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

./init.sh
env_before="$(sha256sum .env)"
log_before="$(sha256sum data/logs/access.log)"
./init.sh
[[ "$env_before" == "$(sha256sum .env)" ]]
[[ "$log_before" == "$(sha256sum data/logs/access.log)" ]]
source .env

cleanup() {
    local result="$?"
    if ((result != 0)); then
        docker compose ps -a >&2 || true
        docker compose logs --tail 50 web >&2 || true
    fi
    docker compose down
}
trap cleanup EXIT

./deploy.sh
[[ "$(curl -fsS "http://127.0.0.1:$WEB_PORT/healthz")" == healthy ]]
[[ "$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:$WEB_PORT/")" == 401 ]]
for page in / /report.md /summary.csv; do
    curl -fsS -u "$WEB_USER:$WEB_PASSWORD" "http://127.0.0.1:$WEB_PORT$page" > /dev/null
done
[[ "$(docker compose exec -T web id -u)" != 0 ]]
image_size="$(docker image inspect logops-web:1.0 --format '{{.Size}}')"
((image_size < 300000000))

# CI shares the runner filesystem. Exercise the healthy branch independently
# from its current usage, then explicitly exercise the disk threshold.
sed -i -e 's/^DISK_THRESHOLD=.*/DISK_THRESHOLD=100/' -e 's/^MEM_THRESHOLD=.*/MEM_THRESHOLD=100/' .env
./check.sh
sed -i 's/^DISK_THRESHOLD=.*/DISK_THRESHOLD=0/' .env
disk_code=0
./check.sh || disk_code="$?"
[[ "$disk_code" == 1 ]]
grep -Fq '超过阈值 0%' var/alert.log
sed -i 's/^DISK_THRESHOLD=.*/DISK_THRESHOLD=100/' .env

./cron.sh install
./cron.sh install
[[ "$(crontab -l | grep -c '^# BEGIN LOGOPS CHECK$')" == 1 ]]
[[ "$(crontab -l | grep -c 'var/cron.log')" == 2 ]]
./cron.sh remove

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
printf '部署、巡检和数据保留验收通过。\n'
