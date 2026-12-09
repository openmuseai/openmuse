#!/bin/sh
set -eu

arch=$(uname -m)
memory=$(awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo)
disk=$(df -Pm /opt | awk 'NR == 2 {print $4}')
swap=$(awk '/^SwapTotal:/ {total = $2} /^SwapFree:/ {print int((total-$2)/1024)}' /proc/meminfo)
runtime=$(docker info --format '{{range $name, $details := .Runtimes}}{{println $name}}{{end}}')
printf 'architecture=%s\navailableMemoryMiB=%s\nfreeDiskMiB=%s\nswapUsedMiB=%s\n' "$arch" "$memory" "$disk" "$swap"

ready=1
if [ "$arch" != x86_64 ]; then echo 'blocker=wrong_architecture'; ready=0; fi
if [ "$memory" -lt 2304 ]; then echo 'blocker=two_lease_memory_headroom'; ready=0; fi
if [ "$disk" -lt 8192 ]; then echo 'blocker=runtime_image_disk_headroom'; ready=0; fi
if ! printf '%s\n' "$runtime" | grep -qx runsc || ! command -v runsc >/dev/null; then
  echo 'blocker=gvisor_not_registered'
  ready=0
fi
if [ ! -s /etc/openmuse-remote-agent/gateway.json ]; then
  echo 'blocker=missing_region_provider_and_model_configuration'
  ready=0
fi
if [ "$ready" -eq 0 ]; then exit 2; fi
