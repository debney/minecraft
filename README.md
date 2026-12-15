# Minecraft Bedrock on AWS (Terraform)

## Quick Restore (One-Liner)

If you ever rebuild or lose the server, run this inside the EC2 instance to restore your world:

```bash
aws s3 sync s3://minecraft-debney-backups/worlds /opt/bedrock/worlds && docker restart bedrock
```

---

## Overview

This project deploys a **Minecraft Bedrock server** on AWS using Terraform.  

It sets up:
- An EC2 instance running `itzg/minecraft-bedrock-server` in Docker  
- An Elastic IP for a stable address  
- A security group for Bedrock's **NetherNet** transport: TCP 19132 (connection
  handshake) + a UDP gameplay range (`19140-19155`), plus legacy UDP 19132  
- Automatic **hourly backups** of world data to S3  
- DNS mapping so players can connect via `minecraft.debney.net`  
- Gameplay tuned through Terraform variables (game rules like keepInventory
  and one-player sleep)  

---

## Prerequisites

- Terraform >= 1.6  
- AWS account with CLI credentials configured  
- Domain `minecraft.debney.net` (DNS managed in Squarespace, pointing to Elastic IP)  

---

## Deploy the server

```bash
terraform init
terraform apply
```

Terraform will:
- Launch an EC2 instance  
- Attach an Elastic IP  
- Install Docker and run the Bedrock server  
- Set up hourly S3 backups  

When complete, outputs will include:

```
server_ip     = "X.X.X.X"
connect_hint  = "Add Server -> Address: minecraft.debney.net  Port: 19132"
```

---

## Connect to the server

1. Open **Minecraft Bedrock Edition** (Windows, Xbox, iOS, Android, etc.).  
2. Go to **Play → Servers → Add Server**.  
3. Enter:  
   - Address: `minecraft.debney.net`  
   - Port: `19132`  
4. Join and play 🎮  

---

## Gameplay settings

Gameplay is configured through variables in `variables.tf`.

Standard options (gamemode, difficulty, view distance, max players, etc.) are
passed to the container as environment variables. **World game rules** are
different — they live inside the world save, not `server.properties`, so
`user_data` applies them via the server console each time a **fresh** world is
created.

| Setting | Variable | Default | Effect |
|---|---|---|---|
| Keep inventory | `keep_inventory` | `false` | `false` = players **drop** their items on death |
| Show coordinates | `show_coordinates` | `true` | Displays coordinates on-screen (needs `allow_cheats = true`) |
| Sleeping percentage | `players_sleeping_percentage` | `0` | `0` = a **single** player sleeping skips the night ("one player sleep"); `100` = everyone must sleep |

> **Note on "social spy":** this is a *Java-server plugin* feature (admins
> reading players' private messages). Vanilla Bedrock has no such feature, so
> there is nothing to enable or disable here.

### Changing a game rule

The EC2 instance uses `lifecycle { ignore_changes = [user_data] }`, so editing
these variables only affects a **freshly rebuilt** server — it does **not**
change the currently running world. There are two levels:

- **Live world (takes effect now):** run the console command on the server (via
  SSM Session Manager → the `bedrock-server` instance):
  ```bash
  sudo docker exec bedrock send-command gamerule keepInventory false
  sudo docker exec bedrock send-command gamerule playerssleepingpercentage 0
  ```
  Confirm a rule's current value by sending it without a value, then reading the log:
  ```bash
  sudo docker exec bedrock send-command gamerule playerssleepingpercentage
  sudo docker logs --tail 5 bedrock
  ```
- **Future rebuilds (durable):** update the variable in `variables.tf` and
  commit. The boot-time console loop re-applies it whenever a new world is
  generated.

For a setting to be both live *and* durable, do both.

### Enabling / disabling cheats

`allow-cheats` is set via the container env, so toggling it on a running world
recreates the container (world preserved) — use the helper:

```bash
sudo /opt/bedrock/set-cheats.sh off   # disable cheats
sudo /opt/bedrock/set-cheats.sh on    # enable cheats
```

With cheats **off**, players can't run commands and on-screen coordinates stop
displaying (the `showcoordinates` rule needs cheats). Game rules already set in
the world are preserved but can't be changed until cheats are re-enabled — so
if you reset the world while cheats are off, re-enable them to re-apply
keepInventory / one-player-sleep, then turn them off again. The `allow_cheats`
variable sets the default for from-scratch rebuilds.

---

## Server version (fixing "InitialConnection-149")

Bedrock requires the **server and client to be on matching versions**. The
`bedrock_version` variable sets which build the server runs (passed to the
image's `VERSION`). Avoid `LATEST`: the newest *server* build can jump ahead of
the retail client and lock players out with `InitialConnection-149`.

If players hit that error, the server and client are out of step. Pin the
server to the build that matches the version their Minecraft **title screen**
shows (client `26.70` "Deep Freeze", protocol 2259 -> server `1.26.70.3`). An
older server still opens a world that a newer server previously upgraded; it
just drops any too-new pack. Change it live on the running world (map
preserved):

```bash
sudo /opt/bedrock/set-version.sh 1.26.70.3
```

When the kids' app later updates, bump both `bedrock_version` and the live
server with the same helper.

---

## Networking: NetherNet ports (fixing "Terracotta" / "Door")

Bedrock **26.60** replaced the old **RakNet** transport with **NetherNet**
(a WebRTC-based system). This changed how clients connect, and a server set up
for the old UDP-19132 world will reject modern clients. The symptoms:

- **"Terracotta"** (can't establish a connection at all): the client can't
  reach the **TCP 19132** signaling port.
- **"Door"** (connects, then "having trouble establishing a connection"): the
  handshake worked but the **gameplay UDP** path is blocked or mis-advertised.

NetherNet needs **three** things, all handled by this repo's Terraform and the
helper scripts:

1. **TCP 19132** open + published — the connection handshake (not UDP).
2. **A UDP gameplay range** open + published (`var.server_udp_ports`, default
   `19140-19155`) — NetherNet uses one UDP port per player. The range must have
   at least `max_players` ports.
3. **`server-udp-ports` pinned with the public IP** — set via the
   `SERVER_UDP_PORTS` env var as `<ELASTIC_IP>:<range>:<range>`. Behind AWS NAT
   and Docker, the server otherwise advertises an address clients can't reach.

The itzg image must be recent enough (≈2026.11+) to honor `SERVER_UDP_PORTS`;
`user_data` runs `docker pull` on every rebuild, and the helper scripts that
recreate the container (`set-version.sh`, `set-cheats.sh`,
`reset-world.sh --seed`) also set these ports. If you ever recreate the
container by hand, include:

```bash
-p 19132:19132/tcp -p 19140-19155:19140-19155/udp \
-e SERVER_UDP_PORTS="<ELASTIC_IP>:19140-19155:19140-19155"
```

Quick server-side health check (over SSM):

```bash
# TCP 19132 should be LISTEN; server-udp-ports should show the EIP + range
PID=$(sudo docker inspect -f '{{.State.Pid}}' bedrock)
sudo nsenter -t "$PID" -n ss -tlnp | grep 19132
sudo grep server-udp-ports /opt/bedrock/server.properties
```

---

## Resetting the world

### Easy way — the helper script

A helper script (`scripts/reset-world.sh`, installed to `/opt/bedrock/` on the
server) does the whole snapshot → wipe → regenerate → re-apply-rules sequence in
one command. On the server (SSM Session Manager → `bedrock-server`):

```bash
sudo /opt/bedrock/reset-world.sh                     # snapshots to S3 first (safe default)
sudo /opt/bedrock/reset-world.sh --no-backup         # skip the snapshot
sudo /opt/bedrock/reset-world.sh --seed 12345        # generate a specific world from a seed
```

A **seed** produces one specific, reproducible world. It only applies to a
newly generated world; `--seed` recreates the container (preserving its other
settings) so the `LEVEL_SEED` takes effect. The `level_seed` variable in
`variables.tf` sets the seed used on a from-scratch rebuild (empty = random).

It's auto-installed on any fresh rebuild via `user_data`. To install it on an
already-running server (or after editing it), see the one-liner in the repo's
`scripts/reset-world.sh` header, or re-run the manual steps below.

### Manual way

This wipes the current world and generates a fresh one. **Back up first** — the
hourly S3 sync mirrors into `.../worlds`, so take a separate dated snapshot the
mirror won't overwrite. Run everything on the server (SSM Session Manager →
`bedrock-server`):

1. **Snapshot the current world** (dated path, kept forever):
   ```bash
   TS=$(date +%Y%m%d-%H%M)
   sudo aws s3 sync /opt/bedrock/worlds "s3://minecraft-debney-backups/snapshots/$TS" --region ap-southeast-2
   echo "Snapshot: s3://minecraft-debney-backups/snapshots/$TS"
   ```
2. **Reset** (moves the old world aside as a second safety copy, regenerates a
   fresh one with the same name so players connect unchanged):
   ```bash
   sudo docker stop bedrock
   sudo mv /opt/bedrock/worlds/SurvivalWorld /opt/bedrock/worlds/SurvivalWorld.old
   sudo docker start bedrock
   ```
3. **Re-apply live game rules** to the fresh world (a new world resets rules to
   Bedrock defaults):
   ```bash
   sudo docker exec bedrock send-command gamerule keepInventory false
   sudo docker exec bedrock send-command gamerule playerssleepingpercentage 0
   ```
4. Once you've confirmed the new world in-game, remove the local copy to free
   disk (the S3 snapshot remains your backup):
   ```bash
   sudo rm -rf /opt/bedrock/worlds/SurvivalWorld.old
   ```

To restore a snapshot later:
```bash
sudo docker stop bedrock
sudo aws s3 sync s3://minecraft-debney-backups/snapshots/<TIMESTAMP> /opt/bedrock/worlds --region ap-southeast-2
sudo docker start bedrock
```

---

## Backups

### Automatic backups
- Terraform creates an S3 bucket: **`minecraft-debney-backups`**  
- The EC2 instance syncs the world save data `/opt/bedrock/worlds` → S3 hourly:
  ```bash
  aws s3 sync /opt/bedrock/worlds s3://minecraft-debney-backups/worlds
  ```
- Only the `worlds/` save data is backed up. The server binary and packs are
  reinstalled automatically on every rebuild, so there's no need to store them.
- S3 versioning is enabled, so even overwritten/deleted files are recoverable.  

### Manual backup
Trigger a backup anytime:
```bash
aws s3 sync /opt/bedrock/worlds s3://minecraft-debney-backups/worlds
```

### Restore from backup
If you rebuild the server:
```bash
aws s3 sync s3://minecraft-debney-backups/worlds /opt/bedrock/worlds
docker restart bedrock
```

Your world will be restored.  

---

## Disaster Recovery Runbook

Use this if the server is destroyed or rebuilt.

1. **Rebuild the server**
   ```bash
   terraform apply
   ```
2. **Restore world data**
   ```bash
   aws s3 sync s3://minecraft-debney-backups/worlds /opt/bedrock/worlds
   docker restart bedrock
   ```
3. **Verify server**
   ```bash
   docker logs -f bedrock
   ```
   Ensure it loads the correct world.  
4. **Check DNS**
   ```bash
   nslookup minecraft.debney.net
   ```
   Should resolve to your Elastic IP.  
5. **Test as a player**
   Connect in Minecraft client → `minecraft.debney.net:19132`.  

---

## Testing Backups

### Dry run
Check what would restore without copying:
```bash
aws s3 sync s3://minecraft-debney-backups/worlds /tmp/test-world --dryrun
```

### Spin up a test server
1. Duplicate repo or rename resources (e.g. `bedrock-test`).  
2. Deploy:
   ```bash
   terraform apply
   ```
3. Restore from S3:
   ```bash
   aws s3 sync s3://minecraft-debney-backups/worlds /opt/bedrock/worlds
   docker restart bedrock
   ```
4. Join via the test server IP.  
5. Destroy when done:
   ```bash
   terraform destroy
   ```

### Spot-check files
```bash
aws s3 ls s3://minecraft-debney-backups/worlds/ --recursive
aws s3 cp s3://minecraft-debney-backups/worlds/BedrockWorld/level.dat .
```

---

## Cleanup

To delete everything:
```bash
terraform destroy
```

⚠️ World data will be lost unless backed up to S3 first.  

---

✅ With this setup you now have:
- Stable DNS (`minecraft.debney.net`)  
- Elastic IP for fixed address  
- Automated + manual S3 backups  
- A clear recovery runbook  
- Procedures to test backups  
- One-liner restore for emergencies 🚀
