# The analysis server for a hosted machine: the server, the patched Ghidra it
# runs and a JDK, nothing else. What it keeps — store, projects, tokens,
# uploads, the EDK2 cache — lives in /data, a folder of the host, so the image
# is replaced whole on every update and the data stays.
#
# Built by Scripts/hosting/build-image.sh, for linux/amd64, and only there:
# nothing is compiled here. The server's files go over the base image
# (`Dockerfile.base`), so an update is these layers alone. The context `server`
# holds the compiled server and its resources, the context itself the
# repository's root.

ARG BASE_IMAGE
FROM ${BASE_IMAGE}
ARG VERSION=dev
# The distribution's layout, which the server reads beside its binary:
# ghidra/ with the owner and the passes, skills/ with the rules it serves.
COPY --from=server --chown=root:root . /opt/byteripper/bin
COPY Skills/ghidra-uefi/owner /opt/byteripper/ghidra/owner
COPY Skills/ghidra-uefi/scripts /opt/byteripper/ghidra/scripts
COPY Skills/ghidra-review /opt/byteripper/skills/ghidra-review
COPY Skills/ghidra-uefi/SKILL.md /opt/byteripper/skills/ghidra-uefi/SKILL.md
COPY Skills/ghidra-uefi/reference /opt/byteripper/skills/ghidra-uefi/reference
COPY Skills/ghidra-ec /opt/byteripper/skills/ghidra-ec
COPY Skills/review-roles /opt/byteripper/skills/review-roles
COPY --chmod=755 Scripts/hosting/entrypoint.sh /opt/byteripper/entrypoint.sh
RUN find /opt/byteripper/ghidra/scripts -type f ! -name '*.java' -delete \
    && printf 'version: %s\nghidra: 12.2, patched by make-patched-ghidra.sh\n' "$VERSION" > /opt/byteripper/VERSION
# glibc keeps an arena of freed memory per thread, up to eight a core. A publish
# parses its module on many threads, and each arena kept what one of them freed.
# Four dry runs of a 12 MiB analysis in a row: a peak of 2.3 GB; with two arenas,
# and memory given back after each long step (TOOL_CONTRACTS M14), of 0.8 GB.
ENV MALLOC_ARENA_MAX=2
VOLUME /data
EXPOSE 8765
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
    CMD curl -fsS -o /dev/null http://127.0.0.1:8765/admin/login || exit 1
# The server writes its owners out on SIGTERM: give it time (compose's
# stop_grace_period) and an init that reaps the owners it outlives.
STOPSIGNAL SIGTERM
ENTRYPOINT ["/opt/byteripper/entrypoint.sh"]
