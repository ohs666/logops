#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
LAB="$(mktemp -d)"
trap 'rm -rf -- "$LAB"' EXIT
mkdir -p "$LAB/bin" "$LAB/conf" "$LAB/tools"
cp "$ROOT_DIR/deploy.sh" "$LAB/"
cp "$ROOT_DIR/tools/release_port.sh" "$LAB/tools/"
touch "$LAB/conf/.htpasswd"
printf 'WEB_PORT=18080\n' > "$LAB/.env"
export TEST_CALLS="$LAB/calls" TEST_CASE=free

cat > "$LAB/bin/ss" <<'MOCK'
#!/usr/bin/env bash
[[ "$*" == '-H -ltnp sport = :18080' ]] || exit 12
case "$TEST_CASE" in
    own|host|changed|hidden) printf 'LISTEN 0 4096 0.0.0.0:18080 0.0.0.0:*\n' ;;
    foreign)
        if [[ ! -f "$TEST_CALLS.stopped" ]]; then
            printf 'LISTEN 0 4096 0.0.0.0:18080 0.0.0.0:*\n'
        fi ;;
esac
exit 0
MOCK
cat > "$LAB/bin/docker" <<'MOCK'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >> "$TEST_CALLS"
case "$*" in
    'compose config --quiet') ;;
    'compose ps --status running -q web')
        case "$TEST_CASE" in own|changed|moved) echo own ;; esac ;;
    'ps --no-trunc -q')
        case "$TEST_CASE" in
            own|changed|moved) echo own ;;
            foreign|nat|udp|unrelated|stopfail) echo foreign ;;
        esac ;;
    'inspect --format '*'.NetworkSettings.Ports'*' own')
        if [[ "$TEST_CASE" == changed || "$TEST_CASE" == moved ]]; then
            printf '8080/tcp\t0.0.0.0\t18081\n'
        else
            printf '8080/tcp\t0.0.0.0\t18080\n'
        fi ;;
    'inspect --format '*'.NetworkSettings.Ports'*' foreign')
        case "$TEST_CASE" in
            udp) printf '8080/udp\t0.0.0.0\t18080\n' ;;
            unrelated) printf '8080/tcp\t0.0.0.0\t18081\n' ;;
            *) printf '80/tcp\t0.0.0.0\t18080\n' ;;
        esac ;;
    'inspect --format {{.Name}} foreign') echo /other-web ;;
    'stop --time 10 foreign')
        [[ "$TEST_CASE" != stopfail ]] || exit 1
        touch "$TEST_CALLS.stopped" ;;
    'inspect --format {{.Image}} own') echo sha256:previous ;;
    'compose build web') exit 77 ;;
    'image tag '*|'image rm '*) ;;
    *) printf '意外调用 %s\n' "$*" >&2; exit 13 ;;
esac
MOCK
cat > "$LAB/bin/sudo" <<'MOCK'
#!/usr/bin/env bash
exit 1
MOCK
chmod +x "$LAB/bin/ss" "$LAB/bin/docker" "$LAB/bin/sudo"
export PATH="$LAB/bin:$PATH"

for TEST_CASE in free own foreign host changed moved nat udp unrelated hidden stopfail; do
    export TEST_CASE
    : > "$TEST_CALLS"
    rm -f -- "$TEST_CALLS.stopped"
    status=0
    bash "$LAB/deploy.sh" > "$LAB/output" 2>&1 || status=$?
    case "$TEST_CASE" in
        host|changed|hidden|stopfail)
            [[ "$status" == 1 ]]
            if [[ "$TEST_CASE" != stopfail ]]; then grep -q '无法读取端口 18080 占用者的 PID' "$LAB/output"; fi
            if grep -q '^compose build\|^compose up\|^image tag' "$TEST_CALLS"; then
                cat "$LAB/output" >&2
                echo '端口释放失败后仍执行了部署操作。' >&2
                exit 1
            fi ;;
        *)
            [[ "$status" == 77 ]]
            grep -q '^compose build web$' "$TEST_CALLS" ;;
    esac
    if [[ "$TEST_CASE" == own ]]; then
        grep -q '当前由本项目 Web 服务使用' "$LAB/output"
    fi
    if [[ "$TEST_CASE" == foreign || "$TEST_CASE" == nat ]]; then
        grep -q '^stop --time 10 foreign$' "$TEST_CALLS"
    else
        if [[ "$TEST_CASE" != stopfail ]] && grep -q '^stop ' "$TEST_CALLS"; then exit 1; fi
    fi
done
printf '部署端口检查与自动释放测试通过。\n'
