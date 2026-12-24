# Every tool the platform needs, pinned by digest or checksum. The host only needs
# Docker and bash, and CI runs exactly the same versions as a laptop.
FROM rhysd/actionlint:1.7.12@sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667 AS actionlint
FROM koalaman/shellcheck:stable@sha256:c9a9cafadb136460fb5a362f6d111427486be1762adb3493d80a56a53c1cc00f AS shellcheck
FROM zricethezav/gitleaks:v8.30.1@sha256:c00b6bd0aeb3071cbcb79009cb16a60dd9e0a7c60e2be9ab65d25e6bc8abbb7f AS gitleaks
FROM prom/prometheus:v3.17.0@sha256:a6f2ddb4d32d78318cb4b13444db5bc15121785be19b74599ae1067a9a20761c AS prometheus

FROM docker:29-cli@sha256:cc8dfc3346c62e18fef4a763004e6a4a09edbe23c2796b5a531bc416fea27439
RUN apk add --no-cache bash curl git openssl unzip
COPY tools.lock install-tools.sh /tmp/
RUN bash /tmp/install-tools.sh /tmp/tools.lock /usr/local/bin
COPY --from=actionlint /usr/local/bin/actionlint /usr/local/bin/
COPY --from=shellcheck /bin/shellcheck /usr/local/bin/
COPY --from=gitleaks /usr/bin/gitleaks /usr/local/bin/
COPY --from=prometheus /bin/promtool /usr/local/bin/
# The project is bind-mounted, so its owner differs from the container user.
RUN git config --system --add safe.directory '*'
ENV IN_TOOLBOX=1 TF_DATA_DIR=/cache/terraform TRIVY_CACHE_DIR=/cache/trivy TF_IN_AUTOMATION=1
WORKDIR /work
ENTRYPOINT ["bash", "/work/platform.sh"]
