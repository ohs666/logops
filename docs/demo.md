# Logops 现场演示操作手册

依据《Unix与Linux系统》课程设计第 7.2 节，现场从 GitHub 克隆开始，按六步完成演示。演示为 8 分钟，随后提问 7 分钟。以下命令适用于当前云服务器 `120.55.118.166`，登录用户为 `ecs-user`，网页使用 8080 端口。

## 课前准备

提前 10 分钟登录阿里云 ECS Workbench，打开终端。也可以在本机 Windows PowerShell 使用现有私钥连接。

```powershell
ssh -i "E:\大三上课程\unix\课设\_logops-ecs.pem" ecs-user@120.55.118.166
```

连接成功后，提示符应包含 `ecs-user`。后面的 Bash 命令均在云服务器上执行。

检查 Docker、Compose、cron 和 GitHub 连通性。

```bash
whoami
docker --version
docker compose version
docker info --format '{{.ServerVersion}}'
systemctl is-active cron
timeout 15 git ls-remote https://github.com/ohs666/logops.git HEAD
docker image ls nginx:1.28-alpine
docker image ls postgres:16-alpine
```

`whoami` 应为 `ecs-user`，cron 应为 `active`，`git ls-remote` 应输出提交哈希，镜像列表应有 `nginx:1.28-alpine`。若镜像尚未缓存，在课前执行以下命令。

```bash
docker pull docker.m.daocloud.io/library/nginx:1.28-alpine
docker tag docker.m.daocloud.io/library/nginx:1.28-alpine nginx:1.28-alpine
docker pull docker.m.daocloud.io/library/postgres:16-alpine
docker tag docker.m.daocloud.io/library/postgres:16-alpine postgres:16-alpine
```

服务器直连 GitHub 曾出现超时。课前可从本机完整仓库生成 Git bundle 并上传，作为离线克隆来源。它包含 main 分支及其提交历史。在 Windows PowerShell 执行以下命令。

```powershell
git -C "E:\大三上课程\unix\课设\logops" bundle create "$env:TEMP\logops-demo.bundle" main
scp -i "E:\大三上课程\unix\课设\_logops-ecs.pem" "$env:TEMP\logops-demo.bundle" ecs-user@120.55.118.166:~/logops-demo.bundle
```

回到服务器确认离线仓库包可读。

```bash
git bundle list-heads "$HOME/logops-demo.bundle"
```

第一步优先从 GitHub 克隆，连接在 20 秒内未完成时自动从该离线包克隆。演示时如采用离线来源，应如实说明。项目更新后需重新生成并上传离线包。

确认云安全组允许展示电脑访问 TCP 8080。浏览器准备两个标签页。

- `https://github.com/ohs666/logops`
- `http://120.55.118.166:8080/`

正式开始前停止旧部署，给新克隆的项目腾出 8080 端口。已有项目位于 `/home/ecs-user/logops`。

```bash
cd ~/logops
./cron.sh remove
docker compose down
ss -lnt | grep ':8080 ' || echo '8080 端口空闲'
```

预期最后显示 `8080 端口空闲`。旧项目的宿主机文件继续保存在原目录。新的演示使用带时间的独立目录，目录内的仓库名仍为 `logops`，Compose 项目名也为 `logops`。

`deploy.sh` 会在构建前检查并释放宿主机端口。其他占用容器会被停止，systemd 服务会通过服务管理器停止，普通进程先接收 TERM，持续监听时再接收 KILL。终端显示停止对象并在 `var/port-release.log` 保存记录。当前服务器已具备免交互 sudo 权限，可处理系统服务。同一 Compose 项目的 Web 容器占用端口时，脚本会继续正常重建。

准备好设计报告、姓名学号分工表和验收截图。演示中直接切换终端与浏览器，课程要求全程实际操作。

## 第一步，从 GitHub 克隆并展示仓库

建议用时 1 分钟。

```bash
DEMO_ROOT="$HOME/logops-demo-$(date +%Y%m%d-%H%M%S-%N)"
mkdir -p "$DEMO_ROOT"
cd "$DEMO_ROOT"
if timeout 20 git clone https://github.com/ohs666/logops.git logops; then
    cd logops
else
    printf '在线克隆未完成，使用课前同步的离线仓库。\n'
    mkdir -p offline
    git clone --branch main "$HOME/logops-demo.bundle" offline/logops
    cd offline/logops
    git remote set-url origin https://github.com/ohs666/logops.git
fi
printf '%s\n' "$PWD" > "$HOME/.logops-demo-dir"
pwd
git remote -v
git --no-pager log -8 --oneline
find . -maxdepth 2 -not -path './.git*' -print | sort
sed -n '1,30p' README.md
```

应看到公开仓库地址、最近的真实提交，以及 `init.sh`、`analyze.sh`、`deploy.sh`、`check.sh`、`cron.sh`、`Dockerfile`、`compose.yml` 等文件。README 顶部给出了克隆、初始化、部署三条命令。`.logops-demo-dir` 保存本次演示目录，便于第二个终端进入同一项目。

可以这样讲解。

> 本项目把日志分析和部署运维封装为 Shell 脚本。现在从 GitHub 克隆项目，后面依次验证初始化、分析、部署、巡检和持久化。

## 第二步，连续初始化两次

建议用时 40 秒。

```bash
./init.sh
sha256sum .env > /tmp/logops-demo-env.sha256
./init.sh
sha256sum -c /tmp/logops-demo-env.sha256
wc -l data/logs/access.log
```

第一次生成 `.env`、随机口令、认证文件和 100000 行合成日志。第二次必须看到 `.env 已存在，跳过`，校验应显示 `.env: OK`，日志应为 100000 行。

> 初始化可以重复运行。第二次执行时保留现有配置，校验值证明随机密码等配置没有被覆盖。样例数据是合成的 Nginx combined 格式日志。

新克隆的项目会生成新的口令。用另一个个人终端连接同一台服务器，进入刚才记录的目录并读取登录信息，供第四步在浏览器输入。

```bash
cd "$(cat "$HOME/.logops-demo-dir")"
grep -E '^WEB_(USER|PASSWORD)=' .env
```

读取口令时使用个人终端，投屏终端继续第三步。

## 第三步，分析日志并手工核对

建议用时 1 分 30 秒。

```bash
./analyze.sh --log data/logs/access.log --top 10 --out out
sed -n '1,100p' out/report.md
head -n 15 out/summary.csv
```

报告包含六类指标，即总请求数、独立 IP、TOP N 页面、状态码分布、5xx 错误路径和按小时请求趋势。输出文件为 `out/report.md`、`out/summary.csv` 和 `out/index.html`。

按顺序核对总请求数、独立 IP 和 5xx 请求数。

```bash
wc -l < data/logs/access.log
awk '{print $1}' data/logs/access.log | sort -u | wc -l
awk '$9 ~ /^5[0-9][0-9]$/ {n++} END {print n+0}' data/logs/access.log
```

默认样例对应 `100000`、`240`、`18181`，应与报告一致。这三个期望值适用于项目自动生成的样例文件。替换输入日志后，应以新文件的独立核对结果为准。

> 日志第 1 列是客户端 IP，第 7 列是请求路径，第 9 列是状态码。脚本通过 awk 提取字段，通过 sort 和 uniq 聚合统计。现在手工复算三个指标，与报告逐项核对。

如教师抽查其他指标，可使用下列命令。

```bash
# TOP 10 路径，去掉查询字符串
awk '{p=$7; sub(/\?.*$/, "", p); print p}' data/logs/access.log | sort | uniq -c | sort -nr | head -n 10

# 状态码分布
awk '{print $9}' data/logs/access.log | sort | uniq -c

# 5xx 状态码与路径
awk '$9 ~ /^5[0-9][0-9]$/ {p=$7; sub(/\?.*$/, "", p); print $9 "\t" p}' data/logs/access.log | sort | uniq -c | sort -nr

# 按日期和小时统计
awk '{t=$4; sub(/^\[/, "", t); split(t,a,":"); print a[1] " " a[2] ":00"}' data/logs/access.log | sort | uniq -c
```

这些简短命令用于核对当前格式完整的样例。正式分析脚本还会过滤无法解析的记录，并对 CSV 字段和 HTML 内容进行转义。

## 第四步，一键部署并在浏览器访问

建议用时 1 分 50 秒。

```bash
./deploy.sh
docker compose ps
docker image ls logops-web:1.0
docker compose exec -T web whoami
curl -fsS http://127.0.0.1:8080/healthz
```

依次检查以下结果。

- `deploy.sh` 完成构建、启动、等待健康、生成报告四个阶段。
- `docker compose ps` 显示 `healthy`，端口映射为宿主机 8080 到容器 8080。
- 多阶段 Web 镜像小于 100 MB，满足课程基础镜像体积要求与选做目标。
- `whoami` 输出 `logops`，证明服务使用非 root 用户。
- 健康接口输出 `healthy`。

切换浏览器并打开 `http://120.55.118.166:8080/`。输入第二步生成的用户名与密码。首次出现用户名和密码输入框时，填写本次生成的凭据，登录后应正常显示报表。

展示网页中的统计指标，以及 Markdown、CSV 下载入口。也可直接访问 `http://120.55.118.166:8080/report.md` 与 `http://120.55.118.166:8080/summary.csv`。

> 部署脚本会等待健康检查通过，再生成并验证报表。Nginx 托管分析产生的静态文件。当前业务由一个 Web 容器提供服务，容器用 logops 用户监听 8080。

## 第五步，停止容器并触发告警

建议用时 1 分钟。

在服务器终端依次执行。记录退出码的命令紧跟巡检命令。

```bash
docker compose stop web
./check.sh
check_rc=$?
printf 'check.sh exit=%s\n' "$check_rc"
tail -n 8 var/alert.log
```

应看到 `check.sh exit=1`，并在 `var/alert.log` 中看到带时间的 `web 容器状态为 exited` 告警。`$?` 表示上一条命令的退出码，因此需要立即保存。

> 现在主动停止 Web 服务，巡检检测到异常，返回 1 并写入告警日志。磁盘超过 80%、内存超过 90% 也会触发告警，阈值由 .env 配置。

## 第六步，展示挂载并验证持久化

建议用时 1 分钟。

先查看已停止容器的挂载信息，再记录文件校验值并重建容器。

```bash
docker inspect "$(docker compose ps -a -q web)" --format '{{range .Mounts}}{{println .Type .Source "->" .Destination}}{{end}}'
checksum_file="$(mktemp /tmp/logops-demo-data.XXXXXX)"
sha256sum data/logs/access.log out/report.md out/summary.csv out/index.html > "$checksum_file"
docker compose up -d --force-recreate --wait --wait-timeout 60 web
sha256sum -c "$checksum_file"
docker compose ps
./check.sh
```

Mounts 应包括下列绑定挂载，左侧源目录位于本次演示的云服务器目录。

| 宿主机文件或目录 | 容器内路径 | 用途 |
| --- | --- | --- |
| `data/logs` | `/var/log/nginx/input` | 提供输入日志 |
| `out` | `/usr/share/nginx/html` | 提供报表文件 |
| `conf/nginx.conf` | `/etc/nginx/nginx.conf` | 提供 Nginx 配置 |
| `conf/.htpasswd` | `/etc/nginx/.htpasswd` | 提供页面认证信息 |

文件校验应全部为 `OK`，容器恢复 `healthy`，巡检显示 `巡检通过`。刷新浏览器，报告应可以继续访问。

> 数据实际保存在云服务器的 data/logs 和 out 目录，通过只读绑定挂载供容器访问。刚才重建了容器，四个文件校验全部通过，证明日志和报表得到保留。

## 最后一分钟，展示定时任务并说明设计

```bash
./cron.sh install
./cron.sh show
```

应看到四项任务，每 5 分钟运行巡检与归档，每天 01:10 生成报告并入库，01:30 全量备份数据库。输出重定向到本项目的 `var/cron.log`。cron 使用服务器时区。巡检任务发现异常时，还会写入 `var/alert.log`。

三个设计取舍可以结合演示说明。

1. 初始化、分析、部署和巡检分别封装，方便单独执行、定位问题，也方便由部署脚本或 cron 组合调用。
2. 分析任务在宿主机运行，生成静态文件，由单个 Nginx 容器提供访问，符合当前数据量与展示需求。
3. 磁盘 80%、内存 90% 采用任务书给定的默认阈值，可在 `.env` 调整。内存使用率根据 `free` 的 available 字段计算。

本次演示结束后，定时任务会继续针对新演示目录运行。需要移除时，在该目录执行 `./cron.sh remove`。

四项新增选做功能的展示命令、镜像体积实测表和恢复核验步骤见[选做功能操作说明](optional-features.md)。

## 教师抽查时可直接使用的命令

### 参数检查

```bash
./analyze.sh --help
./analyze.sh --top
parameter_rc=$?
printf 'parameter exit=%s\n' "$parameter_rc"
```

`--help` 应显示帮助，`--top` 缺少数量应显示用法并返回 `2`。直接执行 `./analyze.sh` 会按默认参数成功分析日志。

### 配置、运行用户和日志

```bash
docker compose config --quiet
docker compose exec -T web id
docker compose exec -T web nginx -t
docker compose logs --tail 20 web
grep -E '^(WEB_PORT|DISK_THRESHOLD|MEM_THRESHOLD|CRON_SCHEDULE|REPORT_SCHEDULE)=' .env
```

### 关键文件

```bash
sed -n '1,180p' init.sh
sed -n '1,180p' analyze.sh
cat Dockerfile
cat compose.yml
sed -n '1,160p' check.sh
```

## 常见提问与回答依据

| 问题 | 本项目中的回答 |
| --- | --- |
| 初始化第二次为什么保留配置 | `init.sh` 先判断 `.env` 是否存在，仅在缺失时生成随机密码并创建文件。现场用 SHA256 验证内容一致。 |
| `set -Eeuo pipefail` 有什么作用 | 启用 ERR trap 继承、错误退出、未定义变量检查和管道失败检测。条件判断中会对预期的非零状态作显式处理。 |
| grep 没有匹配时会怎样 | 返回 1。使用 `set -e` 时需区分预期无匹配与执行失败，用 if 或适当的状态处理控制流程。 |
| 日志是 `.gz` 怎么处理 | 当前分析器读取普通日志。可先用 `gzip -dc` 解压到临时文件，再用 `--log` 传入。 |
| 为什么使用 nginx:1.28-alpine | 准备阶段从该镜像收集 Nginx、动态库和配置，最终 scratch 阶段仅复制运行文件。构建创建 logops 用户并用 USER 指令指定。 |
| 为什么健康检查使用 wget | 最终镜像包含 BusyBox 的 wget，可以请求 `/healthz`。检查用于确认 Nginx 的 HTTP 响应。 |
| 为什么健康检查成功后页面还要验证 | `/healthz` 返回健康响应，报表还依赖文件生成、挂载和认证。部署脚本另外用认证请求验证首页。 |
| 8080 怎么映射 | `.env` 的 WEB_PORT 决定宿主机端口，当前值为 8080，转发到容器 Nginx 的 8080。 |
| 容器停止后会不会自动恢复 | `unless-stopped` 支持进程异常退出等情况下恢复。手工 stop 会保持停止状态，本次通过 compose up 恢复。 |
| down 和 down -v 的区别 | down 移除 Compose 容器及网络，-v 还请求移除声明的命名卷和附属匿名卷。本项目数据使用绑定挂载，两者都不会移除这些宿主机目录。 |
| 如何保证数据库可用 | deploy.sh 先执行 docker compose up --wait db，等待数据库 healthcheck 通过后初始化表并启动 Web，生成分析结果后执行入库。check.sh 同时检查两项服务。 |
| cron 为什么使用绝对路径 | cron 的工作目录和 PATH 与交互终端不同。安装脚本写入绝对项目路径并指定 PATH，输出到 var/cron.log。 |
| 遇到过什么真实问题 | Docker Hub 连接超时，通过可访问的镜像站缓存 Nginx 基础镜像后构建。另一次报表认证返回 401，按当前 .env 刷新认证文件并重启后验证通过。 |
| 某个模块是谁完成的 | 按实际姓名、学号分工表回答，并打开真实 Git 记录和对应脚本说明实现。 |

## 现场恢复命令

异常时先保留终端信息并检查状态。

```bash
docker compose ps -a
docker compose logs --tail 50 web
```

如果停容器后尚未恢复，可以执行下列命令。

```bash
docker compose up -d --wait --wait-timeout 60 web
./check.sh
```

如果报告文件缺失，重新运行分析。

```bash
./analyze.sh --log data/logs/access.log --top 10 --out out
```

如果确认使用当前 `.env` 的凭据仍无法登录，刷新认证文件并重建服务。

```bash
./init.sh --refresh-auth
docker compose up -d --force-recreate --wait --wait-timeout 60 web
```

如果 GitHub 连接失败，第一步会使用课前同步的 Git bundle 完成克隆。课程要求从 clone 开始，并说明演示环境可以断网、镜像应提前缓存。另备镜像导出文件与录屏，现场采用哪台验收机器以教师安排为准。
