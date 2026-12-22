# Include inside the HTTPS server block for a /hiking-mounted API.
location = /hiking/ws/v1/hiking/map-chat/ {
    access_log off;
    if ($args != "") { return 400; }
    proxy_pass http://127.0.0.1:28286/ws/v1/hiking/map-chat/;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header X-Forwarded-Proto https;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header Cookie "";
    proxy_set_header Authorization "";
    proxy_buffering off;
    proxy_read_timeout 75s;
    proxy_send_timeout 75s;
}

location ^~ /hiking/api/admin/v1/map-chat/ {
    # HK-31: keep authenticated bytes and query strings off shared storage.
    proxy_cache off;
    access_log off;
    proxy_set_header If-None-Match $http_if_none_match;
    proxy_set_header If-Match $http_if_match;
    proxy_pass http://127.0.0.1:28286/api/admin/v1/map-chat/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}
