#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "$0")/.." && pwd)"
lab="$(mktemp -d)"
trap 'rm -rf -- "$lab"' EXIT
mkdir -p "$lab/tools" "$lab/bin" "$lab/data/logs"
cp "$ROOT/analyze.sh" "$lab/"
cp "$ROOT"/tools/m2_history.sh "$lab/tools/"
cp "$ROOT/tests/fixtures/access.log" "$lab/data/logs/access.log"
touch "$lab/.env"
cd "$lab"
export TZ=CST-8
today=2027-01-03
export TEST_NOW="$(date -d "$today 12:00" +%s)"
export REAL_DATE="$(command -v date)"
cat > bin/date <<'CLOCK'
#!/usr/bin/env bash
if [[ "$*" == '+%s' ]]; then printf '%s\n' "$TEST_NOW"; else exec "$REAL_DATE" "$@"; fi
CLOCK
chmod +x bin/date
yesterday="$(date -d "$today 12:00 yesterday" +%F)"
old="$(date -d "$today 12:00 7 days ago" +%F)"
keep="$(date -d "$today 12:00 6 days ago" +%F)"
id="$(printf '%064d' 1)"
export TEST_ID="$id" TEST_MIDNIGHT="$(date -d "$today 00:00" +%s)"
export TEST_DOCKER_CALLS="$lab/docker.calls"

# 用确定的 Docker 响应验证命令、时间窗口、标准输出/错误和故障重试。
cat > bin/docker <<'MOCK'
#!/usr/bin/env bash
set -eu
if [[ "$1" == compose && "$*" == "compose ps -a -q web" ]]; then
    printf '%s\n' "$TEST_ID"
    exit
fi
if [[ "$*" == 'compose ps -a -q db' ]]; then exit; fi
[[ "$1 $2 $3" == 'logs --timestamps --since' && "$5" == --until && "$7" == "$TEST_ID" ]]
printf '%s %s\n' "$4" "$6" >> "$TEST_DOCKER_CALLS"
[[ "${TEST_FAIL:-0}" == 0 ]] || exit 17
for event in "$((TEST_MIDNIGHT-1))" "$TEST_MIDNIGHT" "$((TEST_MIDNIGHT+43200))"; do
    if ((event >= $4 && event <= ${6%.*})); then
        printf '%s stream event %s\n' "$(date -u -d "@$event" +%FT%T.000000000Z)" "$event" >&2
    fi
done
MOCK
chmod +x bin/docker
export PATH="$lab/bin:$PATH"

# 八个自然日，填入受管理的文件以及一个无关文件。
for i in {0..7}; do
    day="$(date -d "$today 12:00 $i days ago" +%F)"
    mkdir -p "out/history/$day" "var/log-archive/$day"
    touch "out/history/$day/report.md"
done
touch "out/history/$old/notes.txt" "var/log-archive/$old/web-$id.log"
bash analyze.sh
for file in report.md summary.csv index.html; do
    cmp "out/$file" "out/history/$today/$file"
done
[[ -f "out/history/$keep/report.md" && ! -e "out/history/$old/report.md" ]]
[[ -f "out/history/$old/notes.txt" && ! -e "var/log-archive/$old/web-$id.log" ]]
[[ -d "var/log-archive/$keep" && ! -d "var/log-archive/$old" ]]
for day in "$yesterday" "$today"; do
    [[ "$(grep -c 'stream event' "var/log-archive/$day/web-$id.log")" == 1 ]]
done
cmp data/logs/access.log "$ROOT/tests/fixtures/access.log"
# 同日更新输入与报告；已归档日志只出现一次。
head -n 1 "$ROOT/tests/fixtures/access.log" > data/logs/access.log
bash analyze.sh
grep -Fq '"汇总","总请求数","1"' "out/history/$today/summary.csv"
[[ "$(grep -c 'stream event' "var/log-archive/$today/web-$id.log")" == 1 ]]
# Docker 读取失败时，上一次成功保存的日志保留原样。
prior="$(cksum "var/log-archive/$today/web-$id.log")"
TEST_NOW=$((TEST_NOW+2))
if TEST_FAIL=1 bash analyze.sh > failure.log 2>&1; then exit 1; fi
[[ "$prior" == "$(cksum "var/log-archive/$today/web-$id.log")" ]]
grep -Fq '读取容器日志失败' failure.log
bash analyze.sh
[[ "$(grep -c 'stream event' "var/log-archive/$today/web-$id.log")" == 2 ]]
[[ "$(grep -c 'stream event' "var/log-archive/$yesterday/web-$id.log")" == 1 ]]
# 自定义输出只在指定目录归档报表。
calls="$(cksum "$TEST_DOCKER_CALLS")"
bash analyze.sh --out exercise
cmp exercise/summary.csv "exercise/history/$today/summary.csv"
[[ "$calls" == "$(cksum "$TEST_DOCKER_CALLS")" ]]
echo 'M2 七日归档测试通过。'
