FROM python:3.12-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends curl netcat-openbsd mariadb-client \
    && rm -rf /var/lib/apt/lists/*
COPY requirements/ /tmp/requirements/
RUN pip install -r /tmp/requirements/production.txt
COPY manage.py ./
COPY common/ ./common/
COPY hiking_server/ ./hiking_server/
COPY apps/ ./apps/
COPY deployment/server/docker/scripts/backend-entrypoint.sh /usr/local/bin/backend-entrypoint.sh
RUN chmod +x /usr/local/bin/backend-entrypoint.sh
ENTRYPOINT ["/usr/local/bin/backend-entrypoint.sh"]
