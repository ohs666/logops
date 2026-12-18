# Logops 访问日志分析服务

Logops 使用 Bash 分析 Nginx combined 格式访问日志，生成 Markdown 报告、CSV 汇总和网页，并用 Docker Compose 部署 Nginx。默认通过云服务器的 8080 端口访问，页面要求输入初始化时生成的用户名和口令。

## 快速开始

在已安装 Git、Docker Engine、Compose v2、curl、OpenSSL 和 cron 的 Linux 主机执行以下三条命令。

```bash
git clone https://github.com/ohs666/logops.git && cd logops
./init.sh
./deploy.sh
```

网页地址为 `http://服务器公网IP:8080/`。默认用户名为 `logops`，登录口令由 `init.sh` 随机生成并写入项目目录的 `.env`。完整现场操作见[演示手册](docs/demo.md)。

## 功能

- `init.sh` 检查依赖、生成 `.env`、创建演示日志和 Nginx 登录文件，重复运行时保留已有环境文件与日志。
- `analyze.sh` 统计请求总量、独立 IP、TOP 页面、状态码、5xx 路径和按小时请求量。
- `deploy.sh` 构建 Nginx 镜像、启动服务、等待健康检查并生成报告。
- `check.sh` 检查磁盘、内存、容器健康状态和宿主机端口，异常写入 `var/alert.log` 并返回退出码 1。
- `cron.sh` 安装、查看和移除定时巡检与报告任务。
- Nginx 使用非 root 用户监听容器内 8080 端口，宿主机端口由 `.env` 配置，默认是 8080。

## 云服务器准备

课程环境为 Ubuntu 22.04、Docker Engine 和 Compose v2。云厂商安全组需允许 SSH 与 TCP 8080。使用示例日志进行 HTTP 演示时，可把 8080 入站来源限定为演示电脑的公网 IP。

用 SSH 登录后，安装 Git、Docker、Compose v2、curl、OpenSSL 和 cron。已安装 Docker Engine 与 Compose v2 的服务器保留现有安装。在提供 `docker-compose-v2` 的 Ubuntu 软件源上可执行以下命令。

```bash
sudo apt update
sudo apt install -y git docker.io docker-compose-v2 curl openssl cron
sudo systemctl enable --now docker
sudo systemctl enable --now cron
sudo usermod -aG docker "$USER"
```

执行 `usermod` 后重新建立 SSH 会话，使 Docker 用户组权限生效。当前仓库为公开仓库，使用“快速开始”中的 HTTPS 地址克隆。

若 Ubuntu 软件源找不到 `docker-compose-v2`，按 [Docker 官方 Ubuntu 安装说明](https://docs.docker.com/engine/install/ubuntu/)安装 Docker Engine 和 Compose 插件。上台前在演示服务器运行一次 `./deploy.sh`，缓存 Nginx 基础镜像，然后确认版本与权限。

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

安装 cron 后，默认每 5 分钟巡检一次，每天 01:10 刷新当前输入日志的报告。时间使用服务器时区，执行日志保存在 `var/cron.log`。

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

`docker compose down` 会移除容器和网络。`data/logs`、`out` 与 `.env` 位于仓库目录，删除容器不会删除这些宿主机文件。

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

测试使用 12 行固定样例和 10 万行合成日志。在干净的临时克隆内执行 `bash tests/test_deploy.sh`，可以核对完整部署、告警和数据保留。部署测试会操作该项目的容器及 cron 条目，且需空闲的宿主机 8080 端口。

## 目录结构

```text
logops/
├── analyze.sh
├── check.sh
├── compose.yml
├── conf/nginx.conf
├── cron.sh
├── data/logs/
├── deploy.sh
├── Dockerfile
├── docs/demo.md
├── .env.example
├── init.sh
├── out/
├── tests/fixtures/access.log
├── tests/test_analyze.sh
├── tests/test_deploy.sh
└── tools/generate_sample_log.sh
```

## 小组提交材料

提交前在此 README 末尾补充每位成员的姓名、学号、角色和负责模块，并附真实的测试截图、设计取舍、至少两个实际问题的定位与修复过程，以及组员互评结果。
