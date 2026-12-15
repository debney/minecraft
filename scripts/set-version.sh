#!/usr/bin/env bash
# Pin the Bedrock server to a specific version (or LATEST) WITHOUT wiping the
# world. Because the version is set via the container's VERSION env var, this
# recreates the container (preserving its other settings); the world data on the
# mounted volume is left untouched.
#
#   sudo /opt/bedrock/set-version.sh 1.26.70.3
#   sudo /opt/bedrock/set-version.sh LATEST
#
# Bedrock requires the server and client to be on matching versions. If players
# get "InitialConnection-149", the server and client are out of step: pin the
# server to the build that matches the version their Minecraft title screen
# shows. Client "26.70" (Deep Freeze, protocol 2259) -> use 1.26.70.3.
#
set -euo pipefail

CONTAINER="bedrock"
IMAGE="itzg/minecraft-bedrock-server:latest"

VERSION="${1:-}"
if [[ -z "$VERSION" ]]; then
  echo "Usage: $0 <version|LATEST>   e.g. $0 1.26.60.6" >&2
  exit 2
fi
if [[ $EUID -ne 0 ]]; then
  echo "Please run with sudo." >&2
  exit 1
fi

echo "==> Pinning Bedrock server to VERSION=$VERSION (recreating container; world preserved)"
# Preserve the container's existing env (drop PATH, which the image sets itself,
# and any prior VERSION so ours wins).
mapfile -t EXISTING_ENV < <(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$CONTAINER" | grep '=' | grep -vE '^(PATH=|VERSION=|SERVER_UDP_PORTS=)')

# NetherNet (Bedrock 26.60+) needs TCP signaling on 19132 plus a UDP range for
# gameplay, and the server must advertise the public (Elastic) IP so players
# behind NAT/Docker can reach it. Keep UDP_PORTS in sync with variables.tf
# (server_udp_ports) and the security group. Public IP comes from IMDSv2.
UDP_PORTS="19140-19155"
IMDS_TOKEN="$(curl -s -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 300')"
PUBLIC_IP="$(curl -s -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" http://169.254.169.254/latest/meta-data/public-ipv4)"
if [[ -z "$PUBLIC_IP" ]]; then
  echo "ERROR: could not determine the public IP from instance metadata." >&2
  exit 1
fi

docker stop "$CONTAINER"
docker rm "$CONTAINER"

ENV_ARGS=()
for e in "${EXISTING_ENV[@]}"; do ENV_ARGS+=(-e "$e"); done

docker run -d -it --cap-add=SYS_PTRACE --name="$CONTAINER" \
  -p 19132:19132/tcp \
  -p "${UDP_PORTS}:${UDP_PORTS}/udp" \
  -v /opt/bedrock:/data \
  --restart=always \
  "${ENV_ARGS[@]}" \
  -e VERSION="$VERSION" \
  -e SERVER_UDP_PORTS="${PUBLIC_IP}:${UDP_PORTS}:${UDP_PORTS}" \
  "$IMAGE"

echo "==> Done. Waiting for download + start, then recent log:"
sleep 20
docker logs --tail 20 "$CONTAINER" 2>&1 | grep -iE "version|opening level|server started" | tail -10 || true
