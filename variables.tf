variable "aws_region" {
  type        = string
  default     = "ap-southeast-2" # Sydney
  description = "AWS region to deploy into"
}

variable "instance_type" {
  type        = string
  default     = "t3a.small"
  description = "EC2 size for Bedrock server"
}

variable "server_name" {
  type    = string
  default = "Bedrock-on-AWS"
}
variable "allowed_ingress_cidr" {
  type    = list(string)
  default = ["0.0.0.0/0"] # replace with your home CIDR to lock down
}
variable "enable_ipv6" {
  type    = bool
  default = false
}

# NetherNet (Bedrock 26.60+) gameplay UDP port range. Modern clients connect
# over TCP on the server port (19132) for the handshake, then use ONE UDP port
# per player from this range for gameplay. Must contain at least max_players
# ports. This range is opened in the security group, published by the container,
# and pinned via server-udp-ports (prefixed with the public IP) so players
# behind NAT can be reached. Keep in sync with the helper scripts.
variable "server_udp_ports" {
  type    = string
  default = "19140-19155"
}

# Gameplay
variable "eula" {
  type    = bool
  default = true
}
variable "gamemode" {
  type    = string
  default = "survival"
} # survival|creative|adventure
variable "difficulty" {
  type    = string
  default = "normal"
} # peaceful|easy|normal|hard
variable "level_name" {
  type    = string
  default = "SurvivalWorld"
}

# Optional world-generation seed. Empty = a random world. A seed only takes
# effect when a brand-new world is generated (see scripts/reset-world.sh --seed).
variable "level_seed" {
  type    = string
  default = ""
}

# Bedrock server version passed to the itzg image. "LATEST" tracks the newest
# server build, but that can jump AHEAD of the retail client and lock players
# out ("InitialConnection-149"). Pin to the build matching players' app (their
# title-screen version), and bump it when their app updates. Change it live on a
# running world with scripts/set-version.sh. Client "26.62" -> "1.26.62.1".
variable "bedrock_version" {
  type    = string
  default = "1.26.70.3"
}

# Enables cheats/commands for the world (server.properties allow-cheats). When
# false, players cannot run commands AND on-screen coordinates won't display
# (the showcoordinates game rule requires cheats). Toggle on a running world
# with scripts/set-cheats.sh.
variable "allow_cheats" {
  type    = bool
  default = false
}

# Permission level granted to players joining for the first time
# (server.properties default-player-permission-level). "operator" lets every
# player run commands/cheats. Use "member" to restrict commands to op'd players.
variable "default_player_permission_level" {
  type    = string
  default = "operator"
} # visitor|member|operator

# World game rules (not server.properties settings), so they are applied via the
# server console after the world loads. user_data sets them on every boot so
# freshly generated worlds get them too.
variable "keep_inventory" {
  type    = bool
  default = false
}
variable "show_coordinates" {
  type    = bool
  default = true
}

# Percentage of players that must be in beds to skip the night (Bedrock game
# rule playersSleepingPercentage). 0 = one sleeping player skips the night for
# everyone ("one player sleep"); 100 = every player must be in bed. Re-applied
# on every boot (below) so freshly generated worlds get it too.
variable "players_sleeping_percentage" {
  type    = number
  default = 0
}

variable "view_distance" {
  type    = number
  default = 32
}
variable "max_players" {
  type    = number
  default = 10
}
# Email address to receive alerts (you'll confirm via email)
variable "alert_email" {
  type        = string
  description = "Email address for CloudWatch alarms"
  default     = "debney@gmail.com"
}
