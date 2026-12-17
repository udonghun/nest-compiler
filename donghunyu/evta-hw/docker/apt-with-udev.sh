#!/bin/bash
# libudev.so.1 is dpkg-diverted away in this container (FlexLM crashes through it),
# but apt links against it. Show the real library to apt only, for this one command.
set -e
real=$(ls /lib/x86_64-linux-gnu/libudev.so.1.*.* | grep -v distrib | head -1)
tmp=$(mktemp -d); ln -s "$real" "$tmp/libudev.so.1"
LD_LIBRARY_PATH=$tmp "$@"; rc=$?
rm -rf "$tmp"; exit $rc
