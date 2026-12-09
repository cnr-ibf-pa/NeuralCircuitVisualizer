# syntax=docker/dockerfile:1

# ---------------------------------------------------------------------------
# Stage 1: download three.js with the project's own setup script
# ---------------------------------------------------------------------------
FROM debian:bookworm-slim AS threejs

RUN apt-get update \
    && apt-get install -y --no-install-recommends bash ca-certificates curl wget unzip \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build
COPY threejs_setup.sh .
RUN mkdir -p static/js && bash threejs_setup.sh


# ---------------------------------------------------------------------------
# Stage 2: application image
# ---------------------------------------------------------------------------
FROM python:3.13-slim

# Release version, passed by the CI workflow (vX.Y.Z tag without the "v")
ARG VERSION=dev
LABEL org.opencontainers.image.version="${VERSION}"

ENV APP_VERSION=${VERSION} \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    # The container may run with any UID (docker run --user / compose "user:"),
    # often without a passwd entry, so HOME would be "/" (not writable): gunicorn
    # (>= 25.1) creates its control socket under $HOME/.gunicorn.
    HOME=/tmp \
    # Gunicorn worker count (read natively by gunicorn)
    WEB_CONCURRENCY=3

# Container-internal paths read by settings.py (can be overridden at runtime,
# but then mount the volumes on the new paths). DATA_DIR holds the SQLite file
# used when ENVIRONMENT=dev.
ENV DATA_DIR=/app/data \
    MEDIA_ROOT=/app/media \
    LOG_ROOT_PATH=/app/logs \
    SERVICE_ACCOUNT_FILEPATH_PLACEHOLDER=/app/sa_placeholder.txt

ENV SQLITE_PATH=${DATA_DIR}/db.sqlite3

# ffmpeg binary is needed by the video-export endpoint (api/views.py)
RUN apt-get update \
    && apt-get install -y --no-install-recommends ffmpeg \
    && rm -rf /var/lib/apt/lists/*

# App code lives in /app/src
WORKDIR /app/src

COPY requirements.txt .
RUN pip install -r requirements.txt

COPY . .
COPY --from=threejs /build/static/js/threejs ./static/js/threejs

# Migrations are git-ignored, so generate them at build time.
# Settings require these vars on import: dummy values are used for this step
# only and are NOT kept in the image.
RUN SECRET_KEY=build ALLOWED_HOSTS=localhost \
    OIDC_RP_CLIENT_ID=x OIDC_RP_CLIENT_SECRET=x \
    SERVICE_ACCOUNT_URL=x SERVICE_ACCOUNT_APPKEY=x \
    python manage.py makemigrations api hpc_integration \
    && mkdir -p "$DATA_DIR" "$MEDIA_ROOT" "$LOG_ROOT_PATH" \
    && echo "Hello world!" > "$SERVICE_ACCOUNT_FILEPATH_PLACEHOLDER" \
    && chmod +x docker-entrypoint.sh

VOLUME ["${DATA_DIR}", "${MEDIA_ROOT}", "${LOG_ROOT_PATH}"]

ARG APP_PORT=8000
ENV APP_PORT=${APP_PORT}
EXPOSE ${APP_PORT}


ENTRYPOINT ["./docker-entrypoint.sh"]
# sh -c so that ${APP_PORT} is expanded at runtime; exec keeps gunicorn as PID 1.
CMD ["sh", "-c", "exec gunicorn neural_circuit_visualizer.wsgi:application \
     --bind 0.0.0.0:${APP_PORT} \
     --timeout 3600 \
     --access-logfile - \
     --error-logfile - \
     --capture-output"]
