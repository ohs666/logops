FROM nginx:1.28-alpine

ARG CONTAINER_UID=10001
ARG CONTAINER_GID=10001

RUN addgroup -S -g "${CONTAINER_GID}" logops \
    && adduser -S -D -H -u "${CONTAINER_UID}" -G logops logops \
    && rm -f /etc/nginx/conf.d/default.conf \
    && mkdir -p /tmp/client_temp /tmp/proxy_temp /tmp/fastcgi_temp /tmp/uwsgi_temp /tmp/scgi_temp \
    && chown -R logops:logops /tmp/client_temp /tmp/proxy_temp /tmp/fastcgi_temp /tmp/uwsgi_temp /tmp/scgi_temp

COPY conf/nginx.conf /etc/nginx/nginx.conf

# 使用构建阶段创建的 logops 用户运行 Nginx。
USER logops
EXPOSE 8080
ENTRYPOINT ["nginx"]

HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
    CMD wget -q -O /dev/null http://127.0.0.1:8080/healthz || exit 1

CMD ["-g", "daemon off;"]
