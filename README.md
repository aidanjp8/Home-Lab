# Home Lab

I run a 35-billion-parameter mixture-of-experts language model at a median of 28 tokens per second on a 16 GB consumer GPU, with part of the model in system RAM. Two Proxmox hosts serve everyday self-hosted applications.

## Architecture

```mermaid
flowchart LR
    clients["Laptops and phones"]
    subgraph lab["Home lab"]
        services["Services<br/>2 Proxmox VE hosts<br/>LXC and Docker"]
        dns["DNS<br/>Pi-hole"]
        gpu["Inference<br/>2 GPUs, llama.cpp"]
    end
    clients -- "LAN or mesh VPN" --> services
    clients --> dns
    services --> gpu
```

| Layer | Technology | Role |
|---|---|---|
| Virtualization | Proxmox VE | Two hosts running services in isolated containers |
| Containers | LXC, Docker Compose | LXC for system-level isolation, Docker for packaged applications |
| DNS | Pi-hole | Name resolution and filtering, with the main resolver on a Raspberry Pi 5 |
| Remote access | Tailscale (WireGuard) | Encrypted access from outside the network |
| Inference | llama.cpp, Vulkan | Language models on local GPUs, supervised by systemd |

Addresses and hostnames are left out on purpose.

## Services

| Service | Purpose |
|---|---|
| Jellyfin | Movies and shows |
| Navidrome | Music |
| Kavita | Books and manga |
| Seerr | Media requests |
| Arr stack (Sonarr, Radarr and related apps) | Media automation |
| Actual Budget | Personal budgeting |
| Open WebUI | Chat interface for the local language models |
| Homarr | Dashboard |
| Uptime Kuma | Uptime monitoring |
| Pi-hole (two instances) | DNS and network-wide ad blocking |

## Security

- Remote access goes through Tailscale. Services opened to it are reachable only from enrolled devices.
- The Proxmox hosts accept SSH keys only.
- Script settings live in a `.env` file that Git ignores.

## Self-hosted language models

The main model is larger than the GPU's memory, so most of the work is deciding what stays on the card and what can live in slower memory.

**Hardware:** Intel Core i7-9700K, 32 GB of RAM, AMD Radeon RX 7600 XT (16 GB), NVIDIA GeForce GTX 1660 Ti (6 GB).

| | Main model | Small model |
|---|---|---|
| Model | Qwen4-35B-A3B | Qwen3.5-4B |
| Type | Mixture of experts, hybrid attention | Dense, hybrid attention |
| Parameters | 35.9 B, plus a 20.5 B embedding table | 4.2 B |
| Quantization | IQ4_XS, about 4.6 bits per weight | Q4_K_M, about 5.1 bits per weight |
| Size on disk | 20.5 GB, plus 11.5 GB for the table | 2.7 GB |
| Context limit (configured) | 65,536 tokens | 16,384 tokens |
| Placement | RX 7600 XT and system RAM | GTX 1660 Ti |
| Lifecycle | Loads on demand, unloads after 15 idle minutes | Normally always on |

### Measurements

These come from several days of server logs under normal use, not a controlled benchmark. I reduced the batch size partway through to stop GPU hangs (see [What broke](#what-broke)), so the table shows both settings:

| Main model, median (10th–90th percentile) | Batch of 2,048 | Batch of 512 (current) |
|---|---|---|
| Generation, tokens/s | 31 (27–39), 194 responses | 28 (21–34), 184 responses |
| Prompt processing, tokens/s | 505 (386–580), 146 prompts | 295 (263–329), 73 prompts |

Only responses of at least 100 tokens and prompts with at least 1,000 new tokens are counted. Other settings and the mix of prompts also changed between the two periods, so the batch size may not explain the whole difference.

Loaded, the main model takes about 15 GB of GPU memory and about 15 GB of system RAM, including cached prompts.

### Why a mixture of experts

Generation speed is usually limited by memory bandwidth, because producing a token means reading every weight that takes part. This model has 256 experts per layer and uses 8 of them per token. Counting the parts every token uses, about 3 B of its 35 B parameters are active at a time (the "A3B" in its name). That makes it practical to keep part of the model in system RAM, which is far slower than GPU memory. A dense model this size would read every weight for every token.

The 11.5 GB embedding table is a lookup table: each token needs only a few rows. It stays memory-mapped on disk, and the operating system loads the pages that are used.

### Context and memory

In a standard transformer, the key-value cache grows linearly with context in every layer. Here only one layer in four (10 of 40) keeps such a cache. The others are recurrent and hold a fixed-size state. Counting plain 16-bit keys and values at 65,536 tokens:

```
10 layers × 65,536 tokens × 2 (keys, values) × 2 heads × 256 dimensions × 2 bytes ≈ 1.3 GB
```

The same layout in all 40 layers would need about 5.4 GB, a third of the card. These are estimates from the model's metadata, before any cache compression, not measurements.

### Speculative decoding

A small draft head proposes the next few tokens, and the main model checks them in one batched pass. The main model decides which proposals to keep, so drafting changes the speed, not the output distribution. I haven't yet isolated how much speed it adds.

### Two GPUs, two models

In a one-off test, splitting the main model across both cards gave about 17 tokens per second, against roughly 30 on one card. I haven't isolated the cause. Instead, each card runs its own model. The Vulkan backend lets one build of the inference server drive both the AMD and the NVIDIA card.

### What broke

- **GPU hangs on long prompts.** During a prompt of about 38,000 tokens, a single GPU job exceeded the driver's time limit. I cut the batch submitted per job from 2,048 to 512 tokens so each job finishes sooner. In the first two days after the change, prompts of up to 46,000 tokens ran without a hang. The likely price is slower prompt processing.
- **A newer build made the hangs worse.** I went back to a known-good commit and pinned it.
- **Too little memory headroom.** The main card also drives my displays, so I raised the memory kept free on it from 800 MB to 1,500 MB.

## Design decisions

**Containers over virtual machines.** LXC containers share the host's kernel, so they use less memory than VMs and start faster. The cost is weaker isolation, which I accept for trusted Linux services. A workload that needs its own kernel would get a VM.

**DNS on its own machine.** The main resolver runs on a low-power board, so rebooting a hypervisor doesn't take name resolution down. A second Pi-hole runs on a Proxmox host.

**Mesh VPN for remote access.** Publishing a service exposes any bug in it to the whole internet. With a WireGuard mesh, a device outside the network must be enrolled before it can connect. The cost is a dependency on the provider's coordination service.

**Inference on a separate machine.** Models compete for memory and GPU time. Keeping them off the hypervisors protects the services that need to stay up.

## Automation

Five Bash scripts share one [library](shared/lib.sh) for logging, log rotation, dry runs and email reports.

| Script | What it does |
|---|---|
| [`node-health.sh`](proxmox/scripts/node-health.sh) | Reports temperature, memory, load, ZFS pools, disk usage and guests on a Proxmox host |
| [`pve-update.sh`](proxmox/scripts/pve-update.sh) | Snapshots running guests, prunes old snapshots, updates the host, can reboot if needed |
| [`appdata-backup.sh`](unraid/scripts/appdata-backup.sh) | Makes dated backups of Docker application data, skipping logs, caches and temporary files. Can stop containers while it copies |
| [`container-update.sh`](unraid/scripts/container-update.sh) | Pulls new images, recreates Compose stacks, then flags containers that are down or failing 10 seconds later. Removes dangling images unless `--no-prune` is passed |
| [`ssl-expiry-check.sh`](shared/ssl-expiry-check.sh) | Warns before TLS certificates expire, for live hosts or certificate files |

- Scripts stop on the first unhandled error. An exit trap then cleans up and reports success, warnings or failure, so a failed or interrupted backup still restarts the containers it stopped.
- Old backups are pruned only after a new one succeeds.
- Snapshots protect the guests; they don't roll back the host.
- `--dry-run` logs the main commands instead of running them. It still writes a log and sends the report.

Suggested schedules, the backup plan and a troubleshooting runbook are in [Operations](docs/operations.md).

The scripts run as root. Two target Unraid, which isn't part of the architecture above. I have tested the current versions only against stubbed system commands, not on a live host. Start with a dry run on a Proxmox host:

```bash
git clone https://github.com/aidanjp8/Home-Lab.git && cd Home-Lab
cp .env.example .env    # settings; ignored by Git
./proxmox/scripts/pve-update.sh --dry-run
```
