# Server body of the QA front (front.conf).
access_log /var/log/nginx/fg-access.log fg_noquery;   # real file (the image links access.log to stdout)
error_log /var/log/nginx/fg-error.log warn;
client_max_body_size 100m;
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
location ^~ /api/v1/keys {
    add_header Cache-Control "no-store" always;
    proxy_pass http://fg-sub2api:8080;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
}
location = /qa-webhook { default_type application/json; return 200 '{"ok":true}\n'; }
location / {
    proxy_pass http://fg-sub2api:8080;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_buffering off;
    proxy_hide_header X-Content-Type-Options;   # sub2api sends one; keep exactly one
    add_header X-Content-Type-Options nosniff always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;
}
