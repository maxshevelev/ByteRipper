# The analysis server for a hosted machine: the server, the patched Ghidra it
# runs and a JDK, nothing else. What it keeps — store, projects, tokens,
# uploads, the EDK2 cache — lives in /data, a folder of the host, so the image
# is replaced whole on every update and the data stays.
#
# Built from the repository's root by Scripts/hosting/build-image.sh, for
# linux/amd64: Ghidra's decompiler is built here for x86_64.

ARG SWIFT_IMAGE=swift:6.2.4-noble
ARG UBUNTU_IMAGE=ubuntu:24.04

# ---------- The server ----------
FROM ${SWIFT_IMAGE} AS server
# The headers of the C libraries the decompressors link.
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends libbz2-dev zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY Packages Packages
COPY Modules Modules
COPY Skills Skills
COPY project.yml project.yml
# The Swift runtime and Foundation linked in, so the last stage needs no toolchain.
RUN swift build -c release --static-swift-stdlib \
        --package-path Packages/ByteRipperServer --product byteripper-server \
    && mkdir -p /out/bin \
    && cp Packages/ByteRipperServer/.build/release/byteripper-server /out/bin/ \
    && for bundle in Packages/ByteRipperServer/.build/release/*.resources; do cp -R "$bundle" /out/bin/; done

# ---------- Ghidra, patched ----------
FROM ${UBUNTU_IMAGE} AS ghidra
ARG GHIDRA_URL=https://github.com/NationalSecurityAgency/ghidra/releases/download/Ghidra_12.2_build/ghidra_12.2_PUBLIC_20261016.zip
ARG GHIDRA_SHA256=2c2cd776db3c1f6a097ba418922378ac3649cadd5e844a6f5f088ae628a7be67
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        binutils ca-certificates curl g++ make openjdk-25-jdk-headless patch perl unzip zip \
    && rm -rf /var/lib/apt/lists/*
COPY Scripts/make-patched-ghidra.sh /build/Scripts/make-patched-ghidra.sh
COPY Skills/ghidra-uefi/language-patch /build/Skills/ghidra-uefi/language-patch
RUN curl -fsSL -o /tmp/ghidra.zip "$GHIDRA_URL" \
    && echo "$GHIDRA_SHA256  /tmp/ghidra.zip" | sha256sum -c - \
    && unzip -q /tmp/ghidra.zip -d /tmp/stock && rm /tmp/ghidra.zip \
    && /build/Scripts/make-patched-ghidra.sh /tmp/stock/ghidra_12.2_PUBLIC /opt/ghidra \
    && rm -rf /tmp/stock /opt/ghidra/docs

# ---------- What runs ----------
FROM ${UBUNTU_IMAGE}
ARG VERSION=dev
# A JDK, not a JRE: the server compiles its owner against the Ghidra it runs.
# curl answers the health check; tar and gzip unpack EDK2 into the cache;
# zip and unzip pack a module's kept project with each revision and restore it.
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates curl gzip openjdk-25-jdk-headless tar tzdata unzip zip \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --user-group --home-dir /data/home --no-create-home byteripper
COPY --from=ghidra /opt/ghidra /opt/ghidra
# The distribution's layout, which the server reads beside its binary:
# ghidra/ with the owner and the passes, skills/ with the rules it serves.
COPY --from=server /out/bin /opt/byteripper/bin
COPY Skills/ghidra-uefi/owner /opt/byteripper/ghidra/owner
COPY Skills/ghidra-uefi/scripts /opt/byteripper/ghidra/scripts
COPY Skills/ghidra-review /opt/byteripper/skills/ghidra-review
COPY Skills/ghidra-uefi/SKILL.md /opt/byteripper/skills/ghidra-uefi/SKILL.md
COPY Skills/ghidra-uefi/reference /opt/byteripper/skills/ghidra-uefi/reference
COPY Skills/ghidra-ec /opt/byteripper/skills/ghidra-ec
COPY Skills/review-roles /opt/byteripper/skills/review-roles
COPY Scripts/hosting/entrypoint.sh /opt/byteripper/entrypoint.sh
RUN find /opt/byteripper/ghidra/scripts -type f ! -name '*.java' -delete \
    && chmod 755 /opt/byteripper/entrypoint.sh /opt/byteripper/bin/byteripper-server \
    && printf 'version: %s\nghidra: 12.2, patched by make-patched-ghidra.sh\n' "$VERSION" > /opt/byteripper/VERSION
ENV PATH="/opt/byteripper/bin:${PATH}" LANG=C.UTF-8 GHIDRA_HOME=/opt/ghidra
VOLUME /data
EXPOSE 8765
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
    CMD curl -fsS -o /dev/null http://127.0.0.1:8765/admin/login || exit 1
# The server writes its owners out on SIGTERM: give it time (compose's
# stop_grace_period) and an init that reaps the owners it outlives.
STOPSIGNAL SIGTERM
ENTRYPOINT ["/opt/byteripper/entrypoint.sh"]
