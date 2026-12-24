FROM python:3.14-alpine@sha256:9d944bbbe74e157fd2489f44c5217fdf29c5edde90a11f1a99626570ae0ce193 AS base

FROM base AS deps
COPY requirements.txt .
RUN pip install --no-cache-dir --no-deps --require-hashes --target /deps -r requirements.txt

FROM deps AS test
WORKDIR /src
COPY *.py ./
RUN PYTHONPATH=/deps python -m unittest -v

FROM base AS runtime
# Picks up OS fixes published after the pinned base image was built. pip is not
# needed at runtime and is a regular source of scanner findings.
RUN apk upgrade --no-cache && pip uninstall -y pip && rm -rf /root/.cache
COPY --from=deps /deps /deps
WORKDIR /app
COPY server.py loadgen.py ./
ARG APP_VERSION=dev
ARG FAULT_RATE=0
ENV PYTHONPATH=/deps PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 \
    APP_VERSION=$APP_VERSION FAULT_RATE=$FAULT_RATE
USER 65532:65532
EXPOSE 8080 9102
CMD ["python", "server.py"]
