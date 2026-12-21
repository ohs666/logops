FROM nginx:1.28-alpine AS prepare

ARG CONTAINER_UID=10001
ARG CONTAINER_GID=10001

COPY conf/nginx.conf /etc/nginx/nginx.conf
# 在准备阶段校验配置、创建用户并收集运行文件。
RUN addgroup -S -g "${CONTAINER_GID}" logops \
    && adduser -S -D -H -u "${CONTAINER_UID}" -G logops logops \
    && mkdir -p /tmp/client_temp /tmp/proxy_temp /tmp/fastcgi_temp /tmp/uwsgi_temp /tmp/scgi_temp \
    && nginx -t \
    && mkdir -p /runtime/bin /runtime/usr/sbin /runtime/etc/nginx /runtime/tmp \
       /runtime/usr/share/nginx/html /runtime/var/cache/nginx /runtime/var/log/nginx \
    && chmod 1777 /runtime/tmp \
    && cp /usr/sbin/nginx /runtime/usr/sbin/ \
    && cp /bin/busybox /runtime/bin/ \
    && ln -s busybox /runtime/bin/sh \
    && ln -s busybox /runtime/bin/wget \
    && ln -s busybox /runtime/bin/id \
    && ln -s busybox /runtime/bin/whoami \
    && ln -s /dev/stderr /runtime/var/log/nginx/error.log \
    && cp /etc/passwd /etc/group /runtime/etc/ \
    && cp /etc/nginx/nginx.conf /etc/nginx/mime.types /runtime/etc/nginx/ \
    && ldd /usr/sbin/nginx /bin/busybox > /tmp/runtime-libs \
    && awk '/=> \// {print $3} /^[[:space:]]*\/lib\// {print $1}' /tmp/runtime-libs \
       | sort -u | while IFS= read -r library; do \
           mkdir -p "/runtime$(dirname "$library")"; \
           cp -L "$library" "/runtime$library"; \
       done

FROM scratch AS runtime
COPY --from=prepare /runtime/ /

# 使用构建阶段创建的 logops 用户运行 Nginx。
USER logops
EXPOSE 8080
ENTRYPOINT ["/usr/sbin/nginx"]

HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
    CMD ["/bin/wget", "-q", "-O", "/dev/null", "http://127.0.0.1:8080/healthz"]

CMD ["-g", "daemon off;"]
