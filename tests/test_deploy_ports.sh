#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
LAB="$(mktemp -d)"
trap 'rm -rf -- "$LAB"' EXIT
mkdir -p "$LAB/bin" "$LAB/conf"
cp "$ROOT_DIR/deploy.sh" "$LAB/"
touch "$LAB/conf/.htpasswd"
printf 'WEB_PORT=18080\n' > "$LAB/.env"
export TEST_CALLS="$LAB/calls" TEST_CASE=free

cat > "$LAB/bin/ss" <<'MOCK'
#!/usr/bin/env bash
[[ "$*" == '-H -ltnp sport = :18080' ]] || exit 12
case "$TEST_CASE" in
    own|foreign|host|changed) printf 'LISTEN 0 4096 0.0.0.0:18080 0.0.0.0:*\n' ;;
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
            foreign|nat|udp|unrelated) echo foreign ;;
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
    'inspect --format {{.Image}} own') echo sha256:previous ;;
    'compose build web') exit 77 ;;
    'image tag '*|'image rm '*) ;;
    *) printf '意外调用 %s\n' "$*" >&2; exit 13 ;;
esac
MOCK
chmod +x "$LAB/bin/ss" "$LAB/bin/docker"
export PATH="$LAB/bin:$PATH"

for TEST_CASE in free own foreign host changed moved nat udp unrelated; do
    export TEST_CASE
    : > "$TEST_CALLS"
    status=0
    bash "$LAB/deploy.sh" > "$LAB/output" 2>&1 || status=$?
    case "$TEST_CASE" in
        foreign|host|changed|nat)
            [[ "$status" == 1 ]]
            grep -q '宿主机 TCP 端口 18080 已被占用' "$LAB/output"
            if grep -q '^compose build\|^compose up\|^image tag' "$TEST_CALLS"; then
                cat "$LAB/output" >&2
                echo '端口冲突后仍执行了部署操作。' >&2
                exit 1
            fi ;;
        *)
            [[ "$status" == 77 ]]
            grep -q '^compose build web$' "$TEST_CALLS" ;;
    esac
    if [[ "$TEST_CASE" == own ]]; then
        grep -q '当前由本项目 Web 服务使用' "$LAB/output"
    fi
done
printf '部署端口预检查测试通过。\n'
