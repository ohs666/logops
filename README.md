# Logops 访问日志分析服务

Logops 使用 Bash 分析 Nginx combined 格式访问日志，生成 Markdown 报告、CSV 汇总和网页，用 Docker Compose 部署 Nginx 与 PostgreSQL。分析历史保存在数据库中，支持七天归档、全量备份与恢复核验。默认通过云服务器的 8080 端口访问，页面要求输入初始化时生成的用户名和口令。

## 快速开始

在已安装 Git、Docker Engine、Compose v2、curl、OpenSSL、util-linux、iproute2、Make 和 cron 的 Linux 主机执行以下三条命令。

```bash
git clone https://github.com/ohs666/logops.git && cd logops
./init.sh
./deploy.sh
```

网页地址为 `http://服务器公网IP:8080/`。默认用户名为 `logops`，登录口令由 `init.sh` 随机生成并写入项目目录的 `.env`。完整现场操作见[演示手册](docs/demo.md)。

## 功能

- `init.sh` 检查依赖、生成 `.env`、创建演示日志和 Nginx 登录文件，重复运行时保留已有环境文件与日志。
- `analyze.sh` 统计请求总量、独立 IP、TOP 页面、状态码、5xx 路径和按小时请求量。
- `deploy.sh` 构建多阶段 Nginx 镜像、启动 Web 和数据库、等待健康检查、生成报告并保存分析历史。
- `check.sh` 检查磁盘、内存、容器健康状态和宿主机端口，异常写入 `var/alert.log` 并返回退出码 1。
- `cron.sh` 安装、查看和移除巡检、归档、日报入库与数据库备份任务。
- `archive.sh` 按服务器自然日采集 Web 和数据库容器日志，报告与日志归档保留当天及之前六天。
- `database.sh` 管理分析历史、全量备份、事务恢复和数据核验，恢复演练结果写入 `var/restore-*.log`。
- `Makefile` 提供 `build`、`up`、`check`、`report` 以及备份恢复等操作入口。
- Nginx 使用非 root 用户监听容器内 8080 端口，宿主机端口由 `.env` 配置，默认是 8080。

## 云服务器准备

课程环境为 Ubuntu 22.04、Docker Engine 和 Compose v2。云厂商安全组需允许 SSH 与 TCP 8080。使用示例日志进行 HTTP 演示时，可把 8080 入站来源限定为演示电脑的公网 IP。

用 SSH 登录后，安装 Git、Docker、Compose v2、curl、OpenSSL 和 cron。已安装 Docker Engine 与 Compose v2 的服务器保留现有安装。在提供 `docker-compose-v2` 的 Ubuntu 软件源上可执行以下命令。

```bash
sudo apt update
sudo apt install -y git docker.io docker-compose-v2 curl openssl cron make util-linux iproute2
sudo systemctl enable --now docker
sudo systemctl enable --now cron
sudo usermod -aG docker "$USER"
```

执行 `usermod` 后重新建立 SSH 会话，使 Docker 用户组权限生效。当前仓库为公开仓库，使用“快速开始”中的 HTTPS 地址克隆。

若 Ubuntu 软件源找不到 `docker-compose-v2`，按 Docker 官方 Ubuntu 安装说明安装 Docker Engine 和 Compose 插件。上台前在演示服务器运行一次 `./deploy.sh`，缓存 Nginx 基础镜像与 PostgreSQL 镜像，然后确认版本与权限。[Docker 安装说明](https://docs.docker.com/engine/install/ubuntu/)

```bash
docker --version
docker compose version
docker info --format '{{.ServerVersion}}'
```

## 一键部署

在仓库根目录运行下面两条命令。Git 已记录脚本的执行权限。

```bash
./init.sh
./deploy.sh
```

首次初始化会生成随机口令，保存到权限为 600 的 `.env` 文件。浏览器打开 `http://服务器公网IP:8080/` 后，输入默认用户名 `logops` 和 `.env` 中的 `WEB_PASSWORD`。演示前在不投屏的终端准备口令。

部署完成后，也可在服务器上验证：

```bash
set -a
source .env
set +a
curl -fsS "http://127.0.0.1:$WEB_PORT/healthz"
curl -u "$WEB_USER:$WEB_PASSWORD" "http://127.0.0.1:$WEB_PORT/"
```

健康检查地址 `/healthz` 不需要登录，报告页面、Markdown 和 CSV 均需要登录。

部署前会检查 `.env` 中 `WEB_PORT` 对应的宿主机 TCP 端口。当前项目的 Web 容器占用该端口时可正常重建。其他占用者会自动停止，Docker 容器通过 `docker stop` 停止，systemd 管理的服务通过 `systemctl stop` 停止，普通进程先接收 TERM，持续监听时再接收 KILL。端口释放后继续部署。终端会显示被停止的容器、服务或 PID，相关停止操作追加到 `var/port-release.log`。处理其他用户的程序或系统服务时需要相应权限，脚本会使用可用的免交互 sudo 权限。

## 日志分析

默认分析 `data/logs/access.log`。首次运行 `init.sh` 会生成 100000 行合成 Nginx combined 格式日志，IP 地址来自文档专用网段。

```bash
./analyze.sh --help
./analyze.sh --log data/logs/access.log --top 10 --out out
```

输出文件为 `out/index.html`、`out/report.md` 和 `out/summary.csv`。将同格式的日志放到 `data/logs/access.log` 后重新运行分析，Nginx 会读取更新后的结果。演示数据为 100000 条有效请求、240 个独立 IP、18181 条 5xx 请求。

## 巡检与现场演示

运行一次巡检：

```bash
./check.sh
```

安装 cron 后，默认每 5 分钟巡检并采集容器日志，每天 01:10 生成报告并入库，01:30 全量备份数据库。时间使用服务器时区，执行日志保存在 `var/cron.log`。

```bash
./cron.sh install
./cron.sh show
```

服务器准备完成后，按[现场演示手册](docs/demo.md)走完六步，每步都有命令和验收结果。

## 常用命令

```bash
docker compose ps
docker compose logs --tail 50 web
docker compose restart web
./check.sh
./cron.sh remove
docker compose down
```

`docker compose down` 会移除容器和网络。输入日志、报告、归档和备份保存在宿主机目录，数据库使用命名卷 `db-data` 持久化。`docker compose down -v` 会同时删除数据库卷。

修改 `.env` 中的 `WEB_PASSWORD` 后，重新生成 Nginx 登录文件并重建服务：

```bash
./init.sh --refresh-auth
./deploy.sh
```

## 日志计算规则

- 总请求数为成功解析的 Nginx combined 格式记录数。
- 独立 IP 按日志首列去重。
- 页面路径取请求行中的 URL 路径，去掉查询字符串后聚合。
- 状态码取 HTTP 响应状态。
- 5xx 分布按状态码和路径统计。
- 按小时统计使用日志时间戳中的小时字段，保留日志中记录的时间，不进行时区转换。

## 运行测试

```bash
bash tests/test_analyze.sh
```

测试使用 12 行固定样例、10 万行合成日志和可控制时间的七日归档样例。在干净的临时克隆内执行 `bash tests/test_deploy.sh`，可以核对完整部署、配置升级、告警、数据保留、恢复演练及 Makefile。部署测试会操作该测试项目的容器和数据库卷，临时修改并恢复当前用户的 cron，需空闲的宿主机 8080 端口。

## 选做功能与现场操作

多阶段镜像、七天归档、数据库备份恢复和 Makefile 的操作顺序、核对方法及实测结果见[选做功能操作说明](docs/optional-features.md)。

```bash
make build
make up
make check
make report
make restore-test
```

PostgreSQL 使用 `postgres:16-alpine`，保存分析日期、请求总量、独立 IP、5xx 数量和完整 CSV。数据库口令由初始化脚本生成，保存在 `.env`。`make restore-test` 将全量备份恢复到独立的 `logops_recovery` 数据库，并核对业务记录行数与数据 SHA-256。

## 目录结构

```text
logops/
├── analyze.sh
├── archive.sh
├── check.sh
├── compose.yml
├── conf/nginx.conf
├── cron.sh
├── data/logs/
├── deploy.sh
├── database.sh
├── Dockerfile
├── docs/demo.md
├── docs/optional-features.md
├── .env.example
├── init.sh
├── Makefile
├── out/
├── tests/fixtures/access.log
├── tests/test_analyze.sh
├── tests/test_deploy.sh
└── tools/generate_sample_log.sh
```

## 小组提交材料

### 成员与任务分工

组长列于首位，其余成员按姓氏拼音排列。模块分工同时用于代码复核、测试和答辩准备。

| 姓名 | 学号 | 角色与负责模块 | 答辩准备 | 材料与展示分工 |
| --- | --- | --- | --- | --- |
| 陈乐康 | 202421130234 | 组长，负责总体规划、模块协调、集成验收与进度统筹 | 主答协作与工程，说明总体设计、任务衔接与问题处理过程 | 现场展示主讲与操作，统筹交付材料 |
| 乐莹 | 202421130186 | M4 编排，负责 `compose.yml` 中的服务、网络、端口、挂载和运行配置 | 主答编排与运维，重点准备持久化、端口映射及 Compose 健康检查 | 实验报告撰写，辅助展示 |
| 任博宇 | 202421130322 | M1 初始化，负责 `init.sh`、`.env.example` 和样例日志生成流程 | 配合脚本与文本处理，重点准备依赖检查、随机密码、参数校验和幂等性 | 实验报告撰写，辅助展示，讲解初始化代码 |
| 王凯研 | 202421130003 | M3 容器与镜像，负责 `Dockerfile`、Nginx 配置、非 root 运行和镜像健康检查 | 主答容器与镜像，说明基础镜像、镜像分层、运行用户与健康检查命令 | 实验报告撰写，辅助展示 |
| 肖思奇 | 202421130061 | M5 部署与巡检，负责 `deploy.sh`、`check.sh`、`cron.sh` 的流程与验收 | 配合编排与运维，重点准备等待健康、部署失败处理、阈值告警和 cron | PPT 制作，辅助展示 |
| 徐子涵 | 202421130030 | M2 日志分析，负责 `analyze.sh`、指标核对与分析测试 | 主答脚本与文本处理，说明日志字段、六类指标、参数解析和报表生成 | PPT 制作，辅助展示 |

现场由陈乐康串联六步演示，其他成员按负责模块辅助操作和回答问题。四类提问分别由徐子涵、王凯研、乐莹、陈乐康主备，任博宇和肖思奇补充 M1、M5 的代码细节。各模块负责人提供本模块的报告素材和讲解要点，由报告与 PPT 负责人分别汇总。

### 测试结果与截图

以下八张截图摘自小组提供的《unix操作截图》，保留实际操作输出。演示环境使用 Ubuntu 云服务器、Docker Engine、Compose v2 和宿主机 8080 端口，分析输入为初始化脚本生成的十万行合成 Nginx combined 日志。

| 验证内容 | 操作与观察结果 | 证据 |
| --- | --- | --- |
| 在线克隆 | 从 `https://github.com/ohs666/logops.git` 下载仓库，终端完成对象接收和差异处理 | 图 1 |
| 初始化幂等 | 连续两次执行 `./init.sh`，第二次输出 `.env 已存在，跳过`，日志行数为 100000 | 图 2 |
| 一键部署 | `./deploy.sh` 完成镜像构建、服务启动、健康等待和报告生成，输出部署完成 | 图 3 |
| 容器运行 | `docker ps` 显示 `logops-web:1.0` 处于 `healthy`，宿主机 8080 映射到容器 8080 | 图 4 |
| 健康接口 | `curl http://127.0.0.1:8080/healthz` 返回 `healthy` | 图 5 |
| 网页报表 | 页面展示总请求 100000、独立 IP 240、5xx 请求 18181，以及 TOP 页面、状态码、小时趋势和错误路径 | 图 6 |
| 输出文件 | `out` 目录包含 `index.html`、`report.md` 和 `summary.csv` | 图 7 |
| 定时任务安装 | `./cron.sh show` 列出每 5 分钟巡检、每天 01:10 生成报告的两项任务，并设置日志重定向 | 图 8 |

<details>
<summary>图 1，GitHub 在线克隆</summary>

![图1：从 ohs666/logops 在线克隆仓库成功](docs/screenshots/01-github-clone.png)

</details>

<details>
<summary>图 2，初始化幂等与十万行样例</summary>

![图2：连续运行两次 init.sh，第二次保留配置，样例为100000行](docs/screenshots/02-init-idempotence.png)

</details>

<details>
<summary>图 3，一键部署完成</summary>

![图3：deploy.sh 完成构建、启动、健康等待和报告生成](docs/screenshots/03-deployment.png)

</details>

<details>
<summary>图 4，容器状态与端口映射</summary>

![图4：容器状态为 healthy，宿主机8080端口映射到容器8080](docs/screenshots/04-container-health.png)

</details>

<details>
<summary>图 5，健康接口响应</summary>

![图5：HTTP 健康接口返回 healthy](docs/screenshots/05-health-endpoint.png)

</details>

<details>
<summary>图 6，浏览器中的日志分析报告</summary>

![图6：报表展示100000次请求、240个独立IP和18181次5xx请求](docs/screenshots/06-report-dashboard.png)

</details>

<details>
<summary>图 7，HTML、Markdown 和 CSV 输出</summary>

![图7：out 目录中的 index.html、report.md 和 summary.csv](docs/screenshots/07-generated-reports.png)

</details>

<details>
<summary>图 8，定时巡检与日报任务</summary>

![图8：cron.sh 的帮助、安装结果和两条定时任务](docs/screenshots/08-cron-tasks.png)

</details>

停容器告警与重建持久化的截图待补充，取证按[现场演示手册](docs/demo.md)第五、六步执行。告警需同时记录 `check.sh` 退出码 `1` 与 `var/alert.log`，持久化需记录 Mounts、重建前后文件校验和恢复后的 `healthy` 状态。

### 设计取舍

| 设计内容 | 采用方案 | 选择依据 |
| --- | --- | --- |
| 脚本职责 | 初始化、分析、部署、巡检分别封装，`cron.sh` 统一管理定时任务 | 每个环节可以独立验证，部署脚本按顺序组合调用，定时任务直接复用分析和巡检入口 |
| 计算与展示 | 宿主机 Bash 完成日志分析，Nginx 托管文件，PostgreSQL 保存历史 | 分析、网页读取和历史存储各有明确入口，完整 CSV 与关键指标一同持久化 |
| 镜像与权限 | 准备阶段使用 `nginx:1.28-alpine`，最终阶段从 scratch 收集运行文件，以 `logops` 用户监听 8080 | 多阶段复制收集 Nginx、动态库、BusyBox、用户与配置文件，减少最终交付体积 |
| 配置与数据 | `.env` 集中保存口令、宿主机端口和阈值，日志、报告及配置采用绑定挂载 | 配置可以随环境调整，宿主机目录便于核对数据，容器重建后继续读取原文件 |
| 健康与巡检 | 容器检查 `/healthz`，宿主机巡检同时检查资源、容器状态和发布端口 | 健康状态便于部署脚本等待服务就绪，巡检补充磁盘、内存和宿主机访问检查 |
| 阈值与调度 | 磁盘默认 80%、内存默认 90%，每 5 分钟巡检、每天 01:10 更新报告 | 资源阈值采用任务书默认值，调度适合课程演示和日报生成，参数均可在 `.env` 调整 |
| 运行日志 | Docker 日志设置单文件 `10m`、保留 `3` 个文件，每五分钟按时间窗口采集 Web 和数据库日志 | 运行日志按自然日归档并保留七天，记录采集游标以支持重复执行和失败重试 |
| 历史与恢复 | PostgreSQL 命名卷保存分析历史，pg_dump 全量备份，pg_restore 单事务恢复 | 恢复演练使用独立数据库，备份文件校验、记录行数及完整业务数据校验均保存到验证记录 |

### 实际问题与处理

#### GitHub 克隆连接中断

**现象**　云服务器克隆时出现 `GnuTLS recv error (-110)`，再次通过 HTTPS 访问时出现 GitHub 443 端口连接超时。

**定位**　检查域名解析、代理配置和 HTTPS 请求，并使用 `git ls-remote` 验证 Git 链路。复测时服务器能够获取仓库最新提交，连接恢复。

**处理与验证**　统一使用 `https://github.com/ohs666/logops.git`，在连通性检查通过后重新克隆，图 1 记录了在线下载成功的结果。演示前缓存基础镜像，并保留同步后的 Git bundle，供网络异常时从本地包克隆项目。

#### 健康检查协议不匹配

**现象**　执行 `curl https://127.0.0.1:8080/healthz` 时出现 `SSL routines::wrong version number`。

**定位**　检查 Nginx 配置，当前 `listen 8080` 提供 HTTP 服务。客户端使用 HTTPS 发起 TLS 握手，造成请求协议与服务配置不匹配。

**处理与验证**　将健康检查地址改为 `http://127.0.0.1:8080/healthz`，公网网页统一使用 `http://服务器公网IP:8080/`。图 5 显示修正后的接口返回 `healthy`，图 6 显示浏览器能够打开报表。

### 小组互评

| 成员 | 互评意见 |
| --- | --- |
| 陈乐康 | 统筹总体方案、成员任务和展示顺序，承担系统集成与现场主讲，评价重点为模块衔接、验收完整性和演示连贯性。 |
| 乐莹 | 承担 M4 编排与实验报告撰写，连接运行配置和书面说明，评价重点为挂载、网络、健康检查的理解与报告准确性。 |
| 任博宇 | 承担 M1 初始化、代码讲解与实验报告撰写，负责环境准备的入口，评价重点为依赖检查、配置保留、样例生成和重复执行的验证。 |
| 王凯研 | 承担 M3 容器镜像与实验报告撰写，负责运行环境的解释，评价重点为镜像配置、非 root 运行、Nginx 行为与报告完整性。 |
| 肖思奇 | 承担 M5 部署巡检与 PPT 制作，连接部署、告警和展示材料，评价重点为异常处理、调度配置和操作步骤的可复现性。 |
| 徐子涵 | 承担 M2 日志分析与 PPT 制作，负责指标计算的解释，评价重点为统计正确性、手工核对、报表呈现和讲解清晰度。 |
