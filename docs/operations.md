# Operations

Routine maintenance and troubleshooting for the lab. Addresses and hostnames are left out; replace anything in `<angle brackets>`.

## Backups

Proxmox backs up containers on a schedule with `vzdump`, in snapshot mode with Zstandard compression.

| What | Frequency | Kept |
|---|---|---|
| Most containers | Weekly | 4 copies |
| Containers whose data changes daily | Nightly | 3 to 7 nightly copies |

These cover container disks only. Media and photo drives aren't included.

## Updates

Raspberry Pi OS, Debian and Ubuntu:

```bash
sudo apt update && sudo apt upgrade
```

Proxmox hosts use [`pve-update.sh`](../proxmox/scripts/pve-update.sh), which snapshots running guests first.

Pi-hole, then its block lists:

```bash
pihole -up
pihole -g
```

A Docker Compose stack, from its folder:

```bash
docker compose pull
docker compose up -d
```

## Script schedules

Suggested root crontab entries, assuming the repository is cloned to `/opt/homelab`. Do a dry run of each script first.

On a Proxmox host:

```
0 * * * * /opt/homelab/proxmox/scripts/node-health.sh
0 3 * * 0 /opt/homelab/proxmox/scripts/pve-update.sh --reboot
```

On an Unraid host:

```
0 4 * * * /opt/homelab/unraid/scripts/appdata-backup.sh
0 3 * * 0 /opt/homelab/unraid/scripts/container-update.sh
```

On any one host:

```
0 9 * * 1 /opt/homelab/shared/ssl-expiry-check.sh
```

`--reboot` restarts the host without asking when an update needs it. Leave it out to reboot by hand.

## Troubleshooting

### A service isn't responding

1. On the Proxmox host, check that its container is running: `pct list`
2. For a Docker service, read its logs: `docker logs <container>`
3. Test the connection: `ping <host>`, then `curl <url>`
4. Review the firewall rules.
5. If the configuration is fine, restart it: `docker compose restart <service>`

### Names don't resolve

1. On the Raspberry Pi, check Pi-hole: `systemctl status pihole-FTL`
2. Ask Pi-hole directly: `nslookup <hostname> <pihole-address>`
3. Check that a public resolver answers: `nslookup example.com 1.1.1.1`
4. Look for blocked or failed lookups in Pi-hole's query log.
5. Check `/etc/resolv.conf` on the affected machine, then the Proxmox host's DNS settings.

### Pi-hole isn't blocking

1. Check that clients get Pi-hole as their DNS server from the router's DHCP settings.
2. Update the block lists: `pihole -g`
3. Restart it: `sudo systemctl restart pihole-FTL`
4. Generate a debug log: `pihole -d`

### A container won't start

1. Read the error in the Proxmox task log.
2. Check free space on the host: `df -h`
3. If it starts and then fails, open a shell in it from the host with `pct enter <id>`, then run `journalctl -xe`.

### Tailscale is disconnected

1. Check the service: `systemctl status tailscaled`
2. Sign in again if needed: `sudo tailscale up`
3. Check the device's status in the Tailscale admin console.
4. Check that the firewall isn't blocking Tailscale.
