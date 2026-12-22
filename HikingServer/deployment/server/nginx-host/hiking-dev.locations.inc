location = /hiking/health/ {
    proxy_pass http://127.0.0.1:28286/health/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location ^~ /hiking/api/v1/ {
    # HK-31: keep authenticated bytes and query strings off shared storage.
    proxy_cache off;
    access_log off;
    proxy_set_header If-None-Match $http_if_none_match;
    proxy_set_header If-Match $http_if_match;
    proxy_pass http://127.0.0.1:28286/api/v1/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location = /hiking/api/admin/v1/hiking/cache-events/ {
    # HK-31: keep authenticated bytes and query strings off shared storage.
    proxy_cache off;
    access_log off;
    proxy_set_header If-None-Match $http_if_none_match;
    proxy_set_header If-Match $http_if_match;
    proxy_pass http://127.0.0.1:28286/api/admin/v1/hiking/cache-events/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location = /hiking/api/admin/v1/hiking-capabilities/ {
    # HK-31: keep authenticated bytes and query strings off shared storage.
    proxy_cache off;
    access_log off;
    proxy_set_header If-None-Match $http_if_none_match;
    proxy_set_header If-Match $http_if_match;
    proxy_pass http://127.0.0.1:28286/api/admin/v1/hiking-capabilities/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location = /hiking/api/admin/v1/hiking-regions/ {
    # HK-31: keep authenticated bytes and query strings off shared storage.
    proxy_cache off;
    access_log off;
    proxy_set_header If-None-Match $http_if_none_match;
    proxy_set_header If-Match $http_if_match;
    proxy_pass http://127.0.0.1:28286/api/admin/v1/hiking-regions/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location ^~ /hiking/api/admin/v1/destinations/ {
    # HK-31: keep authenticated bytes and query strings off shared storage.
    proxy_cache off;
    access_log off;
    proxy_set_header If-None-Match $http_if_none_match;
    proxy_set_header If-Match $http_if_match;
    proxy_pass http://127.0.0.1:28286/api/admin/v1/destinations/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location ^~ /hiking/api/admin/v1/routes/ {
    # HK-31: keep authenticated bytes and query strings off shared storage.
    proxy_cache off;
    access_log off;
    proxy_set_header If-None-Match $http_if_none_match;
    proxy_set_header If-Match $http_if_match;
    proxy_pass http://127.0.0.1:28286/api/admin/v1/routes/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location = /hiking { return 404; }
location ^~ /hiking/ { return 404; }
include /etc/nginx/map-chat-dev.locations.inc;
