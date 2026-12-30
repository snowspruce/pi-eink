# VPS 边缘 nginx 配置（eink.blueberry.cafe）

> 生产 VPS `ubuntu@43.155.140.105` 上的脱敏模板与运维步骤；实际文件在 VPS：
> `/etc/nginx/sites-available/eink-edge.conf`、`/etc/nginx/conf.d/eink-api-limits.conf`、
> `/etc/nginx/snippets/pi-eink-api-proxy.conf`。本机不再承担公网 TLS（旧
> `com.wangke.pi-eink-tls/acme/renew` 已停用并备份；旧目录
> `~/Library/Application Support/pi-eink-tls.disabled-20261230`）。

## 拓扑

```
手机 App / 浏览器
  │ HTTPS 443（stream SNI → 127.0.0.1:8446 TLS）
  ▼
VPS nginx (eink-edge.conf)
  │ HTTP（明文，仅隧道内）→ 127.0.0.1:9443
  ▼
SSH -R 隧道（Mac: com.wangke.pi-eink-tunnel）
  ▼
Mac viewer 127.0.0.1:8000（严格 E2EE，/api/v1 明文 426）
```

- `/api/v1/e2ee/*` 内容在 App↔Mac viewer 之间端到端加密（Noise NK），VPS 只看到密文与元数据。
- 静态 `privacy.html` / `support.html` / `appcast.xml` / `downloads/` 由 VPS 本地 `/var/www/pi-work` 提供。
- Web/墨水屏页面（`/`、`/act/*`、`/data`）仍经 VPS TLS 终止，不在 E2EE 内；如把 VPS 视为不可信，只在可信局域网或自有 VPN 使用 Web，或后续把 Web 限制为内网（届时同步把 `~/bin/eink-link` 的探测路径从 `/` 改为 `/healthz` 或 `/api/v1/e2ee/info`）。

## eink-edge.conf（要点）

```nginx
server {
    listen 127.0.0.1:8446 ssl;
    server_name eink.blueberry.cafe;
    ssl_certificate     /etc/letsencrypt/live/eink.blueberry.cafe/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/eink.blueberry.cafe/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    add_header Strict-Transport-Security "max-age=31536000" always;
    access_log off;                 # URL 可能带 ?k=<token>，不落盘
    client_max_body_size 2m;        # 其它路径默认

    # 握手：正常 <200B；未认证端点严格限制请求体（防大 body 缓冲 DoS）
    location = /api/v1/e2ee/handshake {
        limit_req zone=eink_handshake_rl burst=10 nodelay;
        limit_req_status 429;
        limit_conn eink_api_conn 12;
        limit_conn_status 429;
        client_max_body_size 4k;
        include /etc/nginx/snippets/pi-eink-api-proxy.conf;
        gzip off;
    }

    # 加密 RPC：唯一允许大 body 的端点（多图上传，匹配 viewer RPC 16MiB 上限）
    location = /api/v1/e2ee/rpc {
        limit_req zone=eink_rpc_rl burst=20 nodelay;
        limit_req_status 429;
        limit_conn eink_api_conn 12;
        limit_conn_status 429;
        client_max_body_size 16m;
        include /etc/nginx/snippets/pi-eink-api-proxy.conf;
        gzip off;
    }

    # 其它 /api/*（e2ee/info、health、旧明文路径）
    location /api/ {
        limit_req zone=eink_api_rl burst=80 nodelay;
        limit_req_status 429;
        limit_conn eink_api_conn 12;
        limit_conn_status 429;
        client_max_body_size 2m;
        include /etc/nginx/snippets/pi-eink-api-proxy.conf;
        gzip off;
    }

    location = /appcast.xml { root /var/www/pi-work; default_type application/xml; add_header Cache-Control "no-cache" always; }
    location /downloads/ { alias /var/www/pi-work/downloads/; autoindex off; }
    location ~ ^/(privacy|support)\.html$ { root /var/www/pi-work; default_type text/html; charset utf-8; add_header Cache-Control "no-cache" always; }

    location / {
        proxy_pass http://127.0.0.1:9443;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_read_timeout 120s;
        proxy_send_timeout 120s;
        proxy_connect_timeout 5s;
        proxy_buffering off;
    }
}
```

## conf.d/eink-api-limits.conf

```nginx
limit_req_zone $binary_remote_addr zone=eink_api_rl:10m rate=20r/s;
limit_req_zone $binary_remote_addr zone=eink_rpc_rl:10m rate=5r/s;
limit_req_zone $binary_remote_addr zone=eink_handshake_rl:10m rate=2r/s;
limit_conn_zone $binary_remote_addr zone=eink_api_conn:10m;
```

## snippets/pi-eink-api-proxy.conf

```nginx
proxy_pass http://127.0.0.1:9443;
proxy_http_version 1.1;
proxy_set_header Host $host;
proxy_set_header X-Forwarded-Proto https;
proxy_set_header X-Real-IP $remote_addr;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
proxy_set_header Connection "";
proxy_read_timeout 3600s;
proxy_send_timeout 3600s;
proxy_connect_timeout 5s;
proxy_buffering off;
proxy_cache off;
```

## 变更与回滚

```sh
TS=$(date +%Y%m%d-%H%M%S)
ssh -p 2222 ubuntu@43.155.140.105 "sudo -n cp /etc/nginx/sites-available/eink-edge.conf /etc/nginx/sites-available/eink-edge.conf.bak-$TS"
# 修改后先测再 reload：
ssh -p 2222 ubuntu@43.155.140.105 'sudo -n nginx -t && sudo -n systemctl reload nginx'
```

- 回滚：把对应 `.bak-<ts>` 覆盖回去并 `nginx -t && systemctl reload nginx`。
- 用 `sudo -n certbot certificates` 与 `systemctl list-timers | grep certbot` 确认 VPS 证书续期（VPS 自管，不依赖 Mac）。
- 校验：`curl -fsS https://eink.blueberry.cafe/api/v1/e2ee/info`（enabled/required=true）；8KB 握手体应被边缘拒绝 `413`；`python3 scripts/gates/g4_tunnel.py` 应 15/15。
- 限流调参：`limit_conn 12` 为单 IP 共享上限，多设备/NAT 后并发高时可按需调整；`/e2ee/rpc` 为 5r/s burst 20，若 App 批量图片/并发请求偶发 429 可放宽到 10r/s burst 30。
