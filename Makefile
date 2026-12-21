SHELL := /bin/bash
.PHONY: help build up check report backup restore-test archive down

help:
	@printf '%s\n' 'make build        初始化并构建镜像' 'make up           一键部署并等待健康' 'make check        执行资源与服务巡检' 'make report       生成报告、七日归档并保存分析历史' 'make backup       全量备份数据库' 'make restore-test  备份、独立恢复并核对数据' 'make archive      更新容器日志七日归档' 'make down         停止服务'

build:
	bash ./init.sh
	docker compose build web

up:
	bash ./init.sh
	bash ./deploy.sh

check:
	bash ./check.sh

report:
	bash ./analyze.sh
	bash ./database.sh record

backup:
	bash ./database.sh backup

restore-test:
	bash ./database.sh exercise

archive:
	bash ./archive.sh

down:
	docker compose down
