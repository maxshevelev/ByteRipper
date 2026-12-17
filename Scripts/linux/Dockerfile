# What the Swift toolchain needs of Ubuntu, what the server runs besides — a JDK
# for Ghidra, and what its decompiler is built with — and no
# toolchain: that is unpacked beside the build (`build.sh`), so the image stays
# small and the gigabytes stay on a disk of one's choosing. Its Ubuntu is loaded
# by `ubuntu-image.sh`.
FROM byteripper-ubuntu:24.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        binutils ca-certificates g++ git libbz2-dev libc6-dev libcurl4-openssl-dev libedit2 libgcc-13-dev \
        libncurses-dev libsqlite3-dev libstdc++-13-dev libxml2-dev libz3-dev lsof make openjdk-25-jdk-headless patch pkg-config tzdata \
        zlib1g-dev zip unzip \
    && rm -rf /var/lib/apt/lists/*
ENV PATH="/work/toolchain/usr/bin:${PATH}" LANG=C.UTF-8
WORKDIR /work/src
