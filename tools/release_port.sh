#!/usr/bin/env bash
# deploy.sh 调用，参数为宿主机 TCP 端口和本项目当前 Web 容器 ID。
set -Eeuo pipefail
PORT="$1"
OWN_CONTAINER="${2:-}"
# 记录本次释放对象，便于展示后恢复原服务。
exec > >(tee -a var/port-release.log) 2>&1
PRIVILEGE=()
if ((EUID != 0)) && command -v sudo >/dev/null && sudo -n true 2>/dev/null; then
    PRIVILEGE=(sudo -n)
fi

listeners() {
    "${PRIVILEGE[@]}" ss -H -ltnp "sport = :$PORT"
}

stop_container() {
    local container="$1" name
    name="$(docker inspect --format '{{.Name}}' "$container")"
    printf '停止端口 %s 的占用容器 %s（%s）。\n' "$PORT" "${name#/}" "${container:0:12}"
    docker stop --time 10 "$container" >/dev/null
}

stop_listener() {
    local pid="$1" running container processes unit main_pid current attempt
    [[ -d "/proc/$pid" ]] || return 0
    if ((pid <= 1 || pid == $$ || pid == PPID)); then
        printf '端口 %s 的监听者 PID %s 需要通过对应的服务管理器释放。\n' "$PORT" "$pid" >&2
        return 1
    fi

    # host 网络模式的容器通过宿主机 PID 识别，停止容器以处理其重启策略。
    running="$(docker ps --no-trunc -q)"
    while IFS= read -r container; do
        [[ -n "$container" ]] || continue
        if ! processes="$(docker top "$container" -eo pid 2>/dev/null)"; then continue; fi
        if awk -v pid="$pid" '$1 == pid {found=1} END {exit !found}' <<< "$processes"; then
            stop_container "$container"
            return
        fi
    done <<< "$running"

    [[ -r "/proc/$pid/cgroup" ]] || { printf '无法读取 PID %s 的进程信息。\n' "$pid" >&2; return 1; }
    unit="$(awk -F / '/\/system.slice\// {for (i=1; i<=NF; i++) if ($i ~ /\.service$/) {print $i; exit}}' "/proc/$pid/cgroup")"
    if [[ -n "$unit" ]]; then
        main_pid="$(systemctl show --property=MainPID --value "$unit")"
        # 服务主进程及同一程序的工作进程通过 systemd 停止，终端/CI 启动的子程序按其自身 PID 处理。
        if [[ "$main_pid" == "$pid" ]] ||
           { [[ "$main_pid" =~ ^[1-9][0-9]*$ ]] && "${PRIVILEGE[@]}" test "/proc/$pid/exe" -ef "/proc/$main_pid/exe"; }; then
            printf '停止端口 %s 的占用服务 %s。\n' "$PORT" "$unit"
            "${PRIVILEGE[@]}" systemctl --no-ask-password stop -- "$unit"
            return
        fi
    fi

    # 普通进程先接收 TERM，仍持有监听端口时再接收 KILL。
    printf '结束端口 %s 的占用进程 PID %s。\n' "$PORT" "$pid"
    if ! "${PRIVILEGE[@]}" env kill -TERM -- "$pid"; then
        [[ ! -d "/proc/$pid" ]] && return 0
        printf '结束 PID %s 需要该进程的管理权限，请配置 sudo 后重试。\n' "$pid" >&2
        return 1
    fi
    for attempt in {1..15}; do
        current="$(listeners)"
        [[ "$current" == *"pid=$pid,"* ]] || return 0
        sleep 0.2
    done
    printf '进程 PID %s 仍在监听，发送 KILL。\n' "$pid"
    "${PRIVILEGE[@]}" env kill -KILL -- "$pid"
}

printf '[预检查] 检查并释放宿主机 TCP 端口 %s。\n' "$PORT"
running="$(docker ps --no-trunc -q)"
own_port=0
while IFS= read -r container; do
    [[ -n "$container" ]] || continue
    bindings="$(docker inspect --format '{{range $target, $bindings := .NetworkSettings.Ports}}{{range $bindings}}{{printf "%s\t%s\t%s\n" $target .HostIp .HostPort}}{{end}}{{end}}' "$container")"
    if ! awk -F '\t' -v port="$PORT" '$1 ~ /\/tcp$/ && $3 == port {found=1} END {exit !found}' <<< "$bindings"; then
        continue
    fi
    if [[ "$container" == "$OWN_CONTAINER" ]]; then
        own_port=1
    else
        stop_container "$container"
    fi
done <<< "$running"

if ((own_port)); then
    printf '端口 %s 当前由本项目 Web 服务使用，可以正常重建。\n' "$PORT"
    exit 0
fi

for attempt in {1..3}; do
    current="$(listeners)"
    if [[ -z "$current" ]]; then
        printf '端口 %s 已就绪，继续部署。\n' "$PORT"
        exit 0
    fi
    pids="$(grep -oE 'pid=[0-9]+' <<< "$current" | cut -d= -f2 | sort -u || true)"
    if [[ -z "$pids" ]]; then
        printf '%s\n' "$current" >&2
        printf '无法读取端口 %s 占用者的 PID，请配置 sudo 权限后重试。\n' "$PORT" >&2
        exit 1
    fi
    while IFS= read -r pid; do
        # 前一个服务停止后，其余工作进程可能已同步退出。
        refreshed="$(listeners)"
        [[ "$refreshed" == *"pid=$pid,"* ]] || continue
        stop_listener "$pid"
    done <<< "$pids"
    sleep 0.2
done
current="$(listeners)"
if [[ -n "$current" ]]; then
    printf '%s\n' "$current" >&2
    printf '端口 %s 的占用者仍在运行或被其他管理器重新启动，请处理该管理器后重试。\n' "$PORT" >&2
    exit 1
fi
printf '端口 %s 已释放，继续部署。\n' "$PORT"
