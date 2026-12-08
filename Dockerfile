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
    # Container-internal paths (can be overridden at runtime)
    MEDIA_ROOT=/app/media \
    # Gunicorn worker count (read natively by gunicorn)
    WEB_CONCURRENCY=3

# ffmpeg binary is needed by the video-export endpoint (api/views.py)
RUN apt-get update \
    && apt-get install -y --no-install-recommends ffmpeg \
    && rm -rf /var/lib/apt/lists/*

RUN useradd --create-home --uid 1000 ncv

# App code lives in /app/src so that settings' LOG_DIR (BASE_DIR/../logs) is /app/logs
WORKDIR /app/src

COPY requirements.txt .
RUN pip install -r requirements.txt

COPY . .
COPY --from=threejs /build/static/js/threejs ./static/js/threejs

# Migrations are git-ignored, so generate them at build time.
# Settings require these vars on import: dummy values are used for this step
# only and are NOT kept in the image.
RUN SECRET_KEY=build ALLOWED_HOSTS=localhost \
    OIDC_RP_CLIENT_ID=x OIDC_RP_CLIENT_SECRET=x OIDC_RP_SIGN_ALGO=RS256 \
    OIDC_OP_AUTHORIZATION_ENDPOINT=x OIDC_OP_TOKEN_ENDPOINT=x \
    OIDC_OP_USER_ENDPOINT=x OIDC_OP_JWKS_ENDPOINT=x \
    SERVICE_ACCOUNT_URL=x SERVICE_ACCOUNT_APPKEY=x SERVICE_ACCOUNT_FILEPATH_PLACEHOLDER=x \
    python manage.py makemigrations api hpc_integration \
    && mkdir -p /app/logs /app/data /app/media \
    && chmod +x docker-entrypoint.sh \
    && chown -R ncv:ncv /app

USER ncv

VOLUME ["/app/data", "/app/media", "/app/logs"]
EXPOSE 8000

ENTRYPOINT ["./docker-entrypoint.sh"]
CMD ["gunicorn", "neural_circuit_visualizer.wsgi:application", \
     "--bind", "0.0.0.0:8000", \
     "--timeout", "3600", \
     "--access-logfile", "-", \
     "--error-logfile", "-", \
     "--capture-output"]
