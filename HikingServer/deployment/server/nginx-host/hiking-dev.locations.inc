location = /hiking/health/ {
    proxy_pass http://127.0.0.1:28286/health/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location ^~ /hiking/api/v1/ {
    proxy_pass http://127.0.0.1:28286/api/v1/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location = /hiking/api/admin/v1/hiking-capabilities/ {
    proxy_pass http://127.0.0.1:28286/api/admin/v1/hiking-capabilities/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location = /hiking/api/admin/v1/hiking-regions/ {
    proxy_pass http://127.0.0.1:28286/api/admin/v1/hiking-regions/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location ^~ /hiking/api/admin/v1/destinations/ {
    proxy_pass http://127.0.0.1:28286/api/admin/v1/destinations/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location ^~ /hiking/api/admin/v1/routes/ {
    proxy_pass http://127.0.0.1:28286/api/admin/v1/routes/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $remote_addr;
}

location = /hiking { return 404; }
location ^~ /hiking/ { return 404; }
include /etc/nginx/map-chat-dev.locations.inc;
