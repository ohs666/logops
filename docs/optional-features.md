# 选做功能操作说明

本次完成多阶段构建、七日归档、数据库全量备份与恢复、Makefile 四项功能。下面的命令在云服务器项目根目录执行。

## 更新与启动

```bash
cd ~/logops
git pull --ff-only
./init.sh
make up
make check
./cron.sh install
```

`init.sh` 为旧版 `.env` 补入数据库参数，保留原有 Web 登录信息和端口。数据库使用 `postgres:16-alpine`，通过 Compose 内部网络运行，数据位于 `db-data` 命名卷。首次部署前缓存所需镜像。

```bash
docker pull docker.m.daocloud.io/library/nginx:1.28-alpine
docker tag docker.m.daocloud.io/library/nginx:1.28-alpine nginx:1.28-alpine
docker pull docker.m.daocloud.io/library/postgres:16-alpine
docker tag docker.m.daocloud.io/library/postgres:16-alpine postgres:16-alpine
docker pull docker.m.daocloud.io/library/nginx:1.28-bookworm
docker tag docker.m.daocloud.io/library/nginx:1.28-bookworm nginx:1.28-bookworm
```

Bookworm 镜像用于体积对比，部署使用前两个镜像。缓存完成后，分析、部署、巡检、归档、备份与恢复均可在本机执行。

## 多阶段构建

准备阶段以 `nginx:1.28-alpine` 为基础，创建运行用户、校验 Nginx 配置，收集 Nginx 可执行文件、动态链接库、BusyBox、用户信息和配置。运行阶段以 `scratch` 为基础，通过 `COPY --from=prepare` 接收这些文件。

```bash
make build
docker image ls
docker history logops-web:1.0
docker compose exec -T web whoami
docker compose exec -T web nginx -t
bash tools/compare_images.sh
cat var/image-sizes.csv
```

应看到两个构建阶段、最终镜像的复制层、运行用户 `logops` 和配置校验成功。体积对比脚本记录镜像 ID、Docker `.Size` 与 `docker export` 的字节数，结果保存在 `var/image-sizes.csv` 和 `var/image-sizes.txt`。

2026 年 12 月 21 日在现有 ECS 的隔离项目中测得以下结果。平台为 Linux amd64，Docker Engine 29.1.3。表中统一采用 `docker export` 导出根文件系统的大小，1 MiB 为 1048576 字节。

| 对比对象 | 根文件系统字节数 | MiB |
| --- | ---: | ---: |
| 官方 nginx:1.28-bookworm | 194931712 | 185.90 |
| 官方 nginx:1.28-alpine | 63164416 | 60.24 |
| 多阶段 Logops 运行镜像 | 9491456 | 9.05 |

课程给出 300 MB 到 100 MB 的优化目标，报告采用当前镜像的实际测量值作为基线和结果。最终镜像满足 100 MB 以内的体积要求。Docker 引擎的存储后端会影响 `.Size` 和 `docker image ls` 的显示，写报告时保留测量字段与单位。

讲解时说明准备阶段负责筛选运行文件，最终镜像的体积下降来自精简后的文件集合。基础镜像由 Bookworm 切换到 Alpine 也会影响体积，表格分别给出这两项基线。

## 七日归档

```bash
make report
make archive
find out/history -maxdepth 2 -type f | sort
find var/log-archive -maxdepth 2 -type f | sort
./cron.sh show
bash tests/test_m2_history.sh
```

报告保存在 `out/history/YYYY-MM-DD/`，当天目录随重新分析而更新。`out/` 根目录保存最新的 HTML、Markdown、CSV。容器日志保存在 `var/log-archive/YYYY-MM-DD/`，文件名包含服务名及容器 ID，涵盖 Web 与数据库的标准输出和标准错误。

保留范围为服务器当天及之前六个自然日。每次分析或归档都会清理超期的受管理文件。采集文件首行保存下一次采集的时间起点，按半开时间区间增量读取 `docker logs`，重复执行可接续采集，失败后可从上次成功的位置重试。部署在重建 Web 容器前采集一次日志。

Docker 的原始日志采用 `json-file`，单文件上限 `10m`、最多三个文件。归档任务每五分钟采集一次，在现场可以通过登录页面产生访问记录，再执行 `make archive` 查看当天文件。采集间隔内产生超过原始日志容量的流量时，早期日志会受到 Docker 容量轮转的影响。

`test_m2_history.sh` 使用固定时钟和独立临时目录构造八天数据，验证第七天边界、跨年日期、午夜分界、重复采集、失败重试，以及自定义输出目录。输出应为 `M2 七日归档测试通过`。

## 数据库全量备份与恢复

### 保存并查看真实分析记录

```bash
make report
./database.sh list
docker compose ps
```

数据库表 `analysis_runs` 保存分析日期、记录时间、请求总量、独立 IP、5xx 请求数和完整汇总 CSV。同一天重复提交相同 CSV 时，主键用于去重。日期采用 UTC，日志和报告归档目录采用服务器时区。

### 一次完成备份与恢复演练

```bash
make restore-test
find var/backups -maxdepth 2 -type f | sort
ls -t var/restore-*.log | head
```

该命令调用 `pg_dump -Fc` 生成业务数据库的全量备份，同时记录备份文件 SHA-256、业务表行数和全表 CSV 的 SHA-256。恢复使用 `pg_restore --single-transaction`，默认目标为独立数据库 `logops_recovery`。恢复后再次查询并计算业务数据校验值，终端与 `var/restore-*.log` 同时记录对比结果。

成功时应看到预期行数等于实际行数、两项数据 SHA-256 相同，以及 `验证结果 PASS`。现场截取这一段终端输出即可作为恢复验证证据。

### 单独执行备份和恢复

```bash
make backup
BACKUP_FILE="$(find "$PWD/var/backups" -name database.dump | sort | tail -n 1)"
./database.sh restore --file "$BACKUP_FILE"
./database.sh verify --file "$BACKUP_FILE"
```

`restore` 默认会更新 `logops_recovery` 中由备份包含的对象。`--database` 可以指定恢复目标，例如 `./database.sh restore --file "$BACKUP_FILE" --database logops_recovery2`。业务库恢复时，将目标明确设置为 `.env` 中的 `DB_NAME`。

备份文件和 `manifest.txt` 成对保存在权限受限的 `var/backups/backup-时间戳/`。每天 01:30 自动备份，现有备份按生成时间逐份保存。数据库账号与口令来自 `.env`。

## Makefile

| 命令 | 完成的操作 | 观察结果 |
| --- | --- | --- |
| `make build` | 初始化并构建多阶段镜像 | 镜像构建成功 |
| `make up` | 初始化、构建、启动服务、等待健康、生成报告并入库 | 部署完成，两个服务健康 |
| `make check` | 检查磁盘、内存、数据库、Web 和 HTTP 端口 | 巡检通过 |
| `make report` | 分析日志、维护七日归档、保存分析历史 | 100000 / 240 / 18181 三项指标 |
| `make archive` | 更新日志归档并清理超期文件 | 七日归档维护完成 |
| `make backup` | 业务数据库全量备份 | 输出备份文件路径 |
| `make restore-test` | 备份、独立恢复和数据核验 | 验证结果 PASS |
| `make down` | 停止并移除当前项目容器与网络 | 宿主机文件和命名卷保留 |

## 本次验收范围

在独立 Compose 项目 `logops-options-lab`、独立数据库卷和宿主机 18080 端口完成验收。正常访问通过 HTTP 验证，页面、Markdown 和 CSV 的匿名请求返回 401，健康接口返回 healthy，Nginx 以非 root 用户运行。

备份恢复测试包含重复入库去重、超过 128 KiB 的 CSV 入库、恢复后行数和完整业务数据校验、删除独立恢复库记录后再次恢复，以及损坏备份文件校验。部署测试同时覆盖配置升级、磁盘告警、停止 Web 后退出码 1、容器重建后文件与数据库记录保留、四条 cron 任务重复安装、部署失败回滚。

在干净的临时克隆中运行以下命令可复现验收。部署测试会清理测试项目的容器与数据库卷。

```bash
bash tests/test_analyze.sh
bash tests/test_deploy.sh
```
