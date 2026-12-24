FROM python:3.15-alpine@sha256:13776e2caf0d34b5e76aedb7cec8682d4912b694e2cfda15ec7391124c1d211b AS base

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
