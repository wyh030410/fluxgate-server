# Server body of the QA front (front.conf).
access_log /var/log/nginx/fg-access.log fg_noquery;   # real file (the image links access.log to stdout)
error_log /var/log/nginx/fg-error.log crit;   # as production (QA 7.5): no per-request lines
client_max_body_size 100m;
# Credential-query refusal, as production (non-comment lines of fluxgate-no-cred-query.conf,
# copied verbatim; deploy-check asserts the copy is identical). Server level, before any location.
if ($fg_refuse_cred_query) {
    rewrite ^ /.fg-credentials-in-query? last;
}
location = /.fg-credentials-in-query {
    internal;
    client_max_body_size 0;
    default_type application/json;
    add_header X-Fluxgate-Mode "sub2api" always;
    return 400 '{"error":"credentials_in_query"}\n';   # fixed body: never echo the query
}
include /etc/nginx/snippets/fluxgate-static.conf;
location = / {
    root /var/www/fluxgate;
    try_files /home.html =404;
    add_header Cache-Control "no-cache" always;
    include /etc/nginx/snippets/fluxgate-site-headers.conf;
}
location ^~ /api/v1/admin/ { default_type application/json; return 404 '{"error":"not_found"}\n'; }
location ^~ /setup { default_type application/json; return 404 '{"error":"not_found"}\n'; }
location = /setup/status { proxy_pass http://fg-sub2api:8080; }
location = /api/v1/desktop/token { default_type application/json; return 401 '{"error":"unauthorized"}\n'; }
# Old desktop client sign-in page, exactly as production (fluxgate-sub2api.conf): static, own CSP,
# no-store; the file is copied into the site directory as compat/desktop-upgrade.html.
location = /oauth/desktop/authorize {
    alias /var/www/fluxgate/compat/desktop-upgrade.html;
    types { }
    default_type "text/html; charset=utf-8";
    add_header Content-Security-Policy "default-src 'none'; style-src 'sha256-sEZNajZcALFHPQv9e/UVJVOJpc2nJf5hOfyKfV/GFhA='; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header Cache-Control "no-store" always;
}
location ^~ /api/v1/keys {
    add_header Cache-Control "no-store" always;
    proxy_pass http://fg-sub2api:8080;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_buffer_size 16k;   # as fluxgate-sub2api-proxy.conf: logout sends about 4.2 KB of headers
    proxy_buffers 8 16k;
    proxy_busy_buffers_size 32k;
}
location = /qa-webhook { default_type application/json; return 200 '{"ok":true}\n'; }
location / {
    proxy_pass http://fg-sub2api:8080;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_buffer_size 16k;   # as fluxgate-sub2api-proxy.conf: logout sends about 4.2 KB of headers
    proxy_buffers 8 16k;
    proxy_busy_buffers_size 32k;
    proxy_buffering off;
    proxy_hide_header X-Content-Type-Options;   # sub2api sends one; keep exactly one
    add_header X-Content-Type-Options nosniff always;
    # Second console CSP, as fluxgate-sub2api.conf location / (deploy-check asserts the same line).
    add_header Content-Security-Policy "script-src 'self' 'unsafe-inline' https://static.airwallex.com https://checkout.airwallex.com; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; frame-src 'self' https://checkout.airwallex.com; connect-src 'self' wss://fluxgate.tech; img-src 'self' data: blob:; font-src 'self' data: https://fonts.gstatic.com; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'" always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;
}
