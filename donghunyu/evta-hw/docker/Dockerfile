# Vivado 2026.1 (full edition, Zynq UltraScale+ only) for synthesizing the
# ZCU102 EVTA bitstream on the lab server sota-AIP.
#
# The image holds only the OS and Vivado's dependencies. Vivado itself is
# installed into a host volume mounted at /tools/Xilinx, so rebuilding the
# image does not mean reinstalling 40 GB.
#
# The license is node-locked to a MAC address. The container gets a fixed
# MAC (see run.sh), so the license follows the container, not the server's
# NIC, and survives moving the volume to another host.
FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=en_US.UTF-8 \
    LC_ALL=en_US.UTF-8

# Vivado 2026.1 supports Ubuntu 22.04. libtinfo5/libncurses5 are still
# loaded by some Vivado tools; 22.04 has them, 24.04 does not.
# lsb-release: Vivado 2026.1 writes the host OS into every generated HDL header; without
# the lsb_release command it cuts /etc/os-release across lines and the Verilog breaks.
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates locales lsb-release sudo git make gcc g++ python3 python3-pip \
        unzip xz-utils file bc rsync curl wget iproute2 net-tools \
        libtinfo5 libncurses5 libtinfo6 libncursesw6 \
        libx11-6 libxext6 libxrender1 libxtst6 libxi6 libxft2 \
        libfreetype6 fontconfig libgtk-3-0 libasound2 libglib2.0-0 \
        libnss3 libsm6 libice6 libgomp1 \
    && locale-gen en_US.UTF-8 \
    && rm -rf /var/lib/apt/lists/*

# Vivado's license library (FlexLM) reads the MAC through libudev when it is
# present, and in a container that path aborts with "realloc(): invalid
# pointer" as soon as a node-locked license file exists (2026-12-17). Without
# libudev FlexLM falls back to reading the interface directly and works.
# dpkg-divert keeps the file moved aside even if a package reinstalls it.
# Only JTAG tools (hw_server) want libudev, and this container never drives a cable.
RUN dpkg-divert --local --rename --add /lib/x86_64-linux-gnu/libudev.so.1

# Same uid as the host account, so files written to the volumes stay ours.
ARG UID=1004
ARG GID=1004
RUN groupadd -g ${GID} sota && useradd -m -u ${UID} -g ${GID} -s /bin/bash sota
USER sota
WORKDIR /work
CMD ["sleep", "infinity"]
