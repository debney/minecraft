#!/usr/bin/env bash
# Reset the Minecraft world: (optional) snapshot -> wipe -> regenerate a fresh
# world -> re-apply game rules. Run on the server as root:
#
#   sudo /opt/bedrock/reset-world.sh                        # snapshot, then random world
#   sudo /opt/bedrock/reset-world.sh --no-backup            # skip the snapshot
#   sudo /opt/bedrock/reset-world.sh --seed 12345           # generate from a specific seed
#   sudo /opt/bedrock/reset-world.sh --no-backup --seed 12345
#
# A seed only applies to a newly generated world. Because the seed is set via the
# container's LEVEL_SEED env var, --seed recreates the container (preserving its
# other settings); without --seed the existing container is simply restarted.
#
set -euo pipefail

# --- Config (matches the Terraform setup in variables.tf) ---
CONTAINER="bedrock"
WORLD_DIR="/opt/bedrock/worlds"
WORLD_NAME="SurvivalWorld"
REGION="ap-southeast-2"
BUCKET="minecraft-debney-backups"
IMAGE="itzg/minecraft-bedrock-server:latest"
# NetherNet gameplay UDP port range (keep in sync with variables.tf
# server_udp_ports and the security group).
UDP_PORTS="19140-19155"
# Game rules re-applied to the fresh world (keep in sync with variables.tf).
KEEP_INVENTORY="false"
SLEEP_PERCENTAGE="0"

BACKUP=1
SEED=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-backup|--skip-backup) BACKUP=0; shift ;;
    --seed) SEED="${2:-}"; shift 2 ;;
    --seed=*) SEED="${1#*=}"; shift ;;
    -h|--help) grep '^#' "$0" | sed 's/^#\{1,\} \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

if [[ $EUID -ne 0 ]]; then
  echo "Please run with sudo." >&2
  exit 1
fi

echo "==> Minecraft world reset starting"
[[ -n "$SEED" ]] && echo "==> Using seed: $SEED"

if [[ $BACKUP -eq 1 ]]; then
  TS="$(date +%Y%m%d-%H%M%S)"
  DEST="s3://$BUCKET/snapshots/$TS"
  echo "==> Backing up current world to $DEST"
  aws s3 sync "$WORLD_DIR" "$DEST" --region "$REGION"
  echo "==> Snapshot saved: $DEST"
else
  echo "==> Skipping backup (--no-backup)"
fi

echo "==> Stopping server"
docker stop "$CONTAINER"

if [[ -n "$SEED" ]]; then
  # A new seed requires recreating the container. Preserve its existing env
  # (dropping PATH, which the image sets itself, and any prior LEVEL_SEED).
  echo "==> Recreating container to apply the seed"
  mapfile -t EXISTING_ENV < <(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$CONTAINER" | grep '=' | grep -vE '^(PATH=|LEVEL_SEED=|SERVER_UDP_PORTS=)')
  # NetherNet (Bedrock 26.60+) needs TCP signaling on 19132 plus a UDP range for
  # gameplay, and the server must advertise the public (Elastic) IP so players
  # behind NAT/Docker can reach it. Public IP comes from IMDSv2.
  IMDS_TOKEN="$(curl -s -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 300')"
  PUBLIC_IP="$(curl -s -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" http://169.254.169.254/latest/meta-data/public-ipv4)"
  if [[ -z "$PUBLIC_IP" ]]; then
    echo "ERROR: could not determine the public IP from instance metadata." >&2
    exit 1
  fi
  docker rm "$CONTAINER"
  echo "==> Deleting world '$WORLD_NAME'"
  rm -rf "${WORLD_DIR:?}/${WORLD_NAME:?}"
  ENV_ARGS=()
  for e in "${EXISTING_ENV[@]}"; do ENV_ARGS+=(-e "$e"); done
  echo "==> Starting server (a fresh world is generated from the seed)"
  docker run -d -it --cap-add=SYS_PTRACE --name="$CONTAINER" \
    -p 19132:19132/tcp \
    -p "${UDP_PORTS}:${UDP_PORTS}/udp" \
    -v /opt/bedrock:/data \
    --restart=always \
    "${ENV_ARGS[@]}" \
    -e LEVEL_SEED="$SEED" \
    -e SERVER_UDP_PORTS="${PUBLIC_IP}:${UDP_PORTS}:${UDP_PORTS}" \
    "$IMAGE"
else
  echo "==> Deleting world '$WORLD_NAME'"
  # The :? guards make the rm abort rather than ever expand to a bare '/'.
  rm -rf "${WORLD_DIR:?}/${WORLD_NAME:?}"
  echo "==> Starting server (a fresh world is generated on boot)"
  docker start "$CONTAINER"
fi

echo "==> Waiting for the world to load, then applying game rules"
sleep 15
applied=0
for _ in $(seq 1 30); do
  if docker exec "$CONTAINER" send-command gamerule keepInventory "$KEEP_INVENTORY" \
     && docker exec "$CONTAINER" send-command gamerule playerssleepingpercentage "$SLEEP_PERCENTAGE"; then
    applied=1
    break
  fi
  sleep 10
done

if [[ $applied -eq 1 ]]; then
  echo "==> Game rules applied: keepInventory=$KEEP_INVENTORY, playerssleepingpercentage=$SLEEP_PERCENTAGE"
else
  echo "!! Could not apply game rules automatically. Once the server is up, run:" >&2
  echo "   sudo docker exec $CONTAINER send-command gamerule keepInventory $KEEP_INVENTORY" >&2
  echo "   sudo docker exec $CONTAINER send-command gamerule playerssleepingpercentage $SLEEP_PERCENTAGE" >&2
fi

echo "==> Done. Fresh world '$WORLD_NAME' is live. Recent log:"
docker logs --tail 8 "$CONTAINER" || true
