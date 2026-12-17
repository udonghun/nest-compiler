#!/usr/bin/env bash
# Build the image and start the Vivado container on sota-AIP (run on the server).
#
#   ./run.sh            build image (if needed) and start container vivado-zcu
#   ./run.sh shell      open a shell inside it
#   ./run.sh status     container state, MAC, limits
#
# Shared server: everything lives under ~/vivado-zcu and in one container.
# CPU and memory are capped so a synthesis run never starves other users.
#
# The image moves libudev aside (see Dockerfile): with it, Vivado's license
# check crashes in a container. Mounting the host's /run/udev does not help.
set -euo pipefail

NAME=vivado-zcu
IMAGE=vivado-zcu:22.04
# Locally administered, fixed. The Vivado license is generated for this MAC.
# Never start a second container with the same MAC.
MAC=02:5a:43:55:39:01
BASE=${HOME}/vivado-zcu
CPUS=${CPUS:-12}
MEM=${MEM:-32g}
HERE=$(cd "$(dirname "$0")" && pwd)

case "${1:-up}" in
  up)
    mkdir -p "$BASE"/{tools,work,xilinx,installer}
    docker build -t "$IMAGE" --build-arg UID="$(id -u)" --build-arg GID="$(id -g)" "$HERE"
    if docker ps -a --format '{{.Names}}' | grep -qx "$NAME"; then
      docker start "$NAME" >/dev/null
    else
      docker run -d --name "$NAME" --hostname vivado-zcu \
        --mac-address "$MAC" --cpus "$CPUS" --memory "$MEM" \
        --restart unless-stopped \
        -v "$BASE/tools:/tools/Xilinx" \
        -v "$BASE/work:/work" \
        -v "$BASE/xilinx:/home/sota/.Xilinx" \
        -v "$BASE/installer:/installer:ro" \
        "$IMAGE" >/dev/null
    fi
    # Vivado 설치기가 root 로 한 번 돌리라는 OS 패키지 스크립트. 볼륨에 있어 이미지
    # 빌드 때는 없으므로 컨테이너를 띄울 때 돌린다(이미 깔려 있으면 금방 끝난다).
    # AMD 가 CRLF 로 배포해서 그대로는 bash 가 못 읽는다.
    libs=/tools/Xilinx/2026.1/Vitis/scripts/installLibs.sh
    # libudev 를 치워 둔 이미지라 apt 는 apt-with-udev.sh 를 거쳐야 돈다.
    docker cp "$(dirname "$0")/apt-with-udev.sh" "$NAME:/usr/local/bin/apt-with-udev.sh"
    docker exec -u 0 "$NAME" chmod 755 /usr/local/bin/apt-with-udev.sh
    if docker exec "$NAME" test -f "$libs"; then
      docker exec -u 0 "$NAME" bash -c "apt-with-udev.sh apt-get update -qq >/dev/null && tr -d '\r' < $libs > /tmp/installLibs.sh && DEBIAN_FRONTEND=noninteractive apt-with-udev.sh bash /tmp/installLibs.sh >/tmp/installLibs.log 2>&1" \
        && echo "   installLibs.sh 완료" || echo "   installLibs.sh 실패 (컨테이너 /tmp/installLibs.log)"
    fi
    "$0" status ;;
  shell)
    exec docker exec -it "$NAME" bash ;;
  status)
    docker ps -a --filter "name=^${NAME}$" --format '{{.Names}}  {{.Status}}  {{.Image}}'
    docker exec "$NAME" cat /sys/class/net/eth0/address
    docker inspect -f 'cpus={{.HostConfig.NanoCpus}} mem={{.HostConfig.Memory}}' "$NAME" ;;
  *) sed -n '2,6p' "$0"; exit 2 ;;
esac
