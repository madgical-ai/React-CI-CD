FROM node:26.14.0-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN HUSKY=0 npm ci
COPY index.html vite.config.ts tsconfig*.json ./
COPY public ./public
COPY src ./src
RUN npm run build

FROM nginx:alpine AS runtime
# Override the main nginx.conf so nginx can run as the non-root "nginx" user:
# - drop the "user nginx;" directive (the master process is already running as
#   nginx, not root, so it would be ignored with a warning)
# - point the pid file at /tmp, which the nginx user can write to
RUN printf '%s\n' \
    'worker_processes auto;' \
    'error_log /var/log/nginx/error.log notice;' \
    'pid /tmp/nginx.pid;' \
    'events {' \
    '    worker_connections 1024;' \
    '}' \
    'http {' \
    '    include /etc/nginx/mime.types;' \
    '    default_type application/octet-stream;' \
    '    log_format main '\''$remote_addr - $remote_user [$time_local] "$request" '\'' \
    '                      '\''$status $body_bytes_sent "$http_referer" '\'' \
    '                      '\''"$http_user_agent" "$http_x_forwarded_for"'\'';' \
    '    access_log /var/log/nginx/access.log main;' \
    '    sendfile on;' \
    '    keepalive_timeout 65;' \
    '    include /etc/nginx/conf.d/*.conf;' \
    '}' > /etc/nginx/nginx.conf
RUN printf '%s\n' \
    'server {' \
    '    listen 80;' \
    '    server_name _;' \
    '    root /usr/share/nginx/html;' \
    '    index index.html;' \
    '    location / {' \
    '        try_files $uri $uri/ /index.html;' \
    '    }' \
    '}' > /etc/nginx/conf.d/default.conf \
    && chown -R nginx:nginx /var/cache/nginx /var/log/nginx /etc/nginx/conf.d
COPY --from=build --chown=nginx:nginx /app/dist/ /usr/share/nginx/html/
USER nginx
EXPOSE 80
CMD ["nginx", "-g", "daemon off;"]