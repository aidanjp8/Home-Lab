#!/usr/bin/env bash
# ============================================================
# container-update.sh — Pull and recreate updated Docker containers
# Recreates Compose stacks; only pulls images for standalone containers
# Usage: ./container-update.sh [--dry-run] [--no-prune] [--stack=NAME]
# ============================================================
set -euo pipefail
source "$(dirname "$0")/../../shared/lib.sh"
init_script "container-update" "$@"

# --- Config ---
COMPOSE_DIR="${DOCKER_COMPOSE_DIR:-/mnt/user/appdata}"
PRUNE="${CONTAINER_UPDATE_PRUNE:-true}"
TARGET_STACK="${TARGET_STACK:-}"   # if set, only update this stack name

# Parse extra flags
for arg in "$@"; do
    case "$arg" in
        --prune) PRUNE=true ;;
        --no-prune) PRUNE=false ;;
        --stack=*) TARGET_STACK="${arg#--stack=}" ;;
        --dry-run) ;;
        *) die "Unknown option: $arg" ;;
    esac
done

require_cmds docker

# ============================================================
# Find all compose stacks
# ============================================================
find_stacks() {
    find "$COMPOSE_DIR" -maxdepth 2 \
        \( -name "docker-compose.yml" -o -name "docker-compose.yaml" -o -name "compose.yml" -o -name "compose.yaml" \) \
        2>/dev/null | sort
}

# ============================================================
# Update a single compose stack
# ============================================================
update_compose_stack() {
    local compose_file="$1"
    local stack_dir
    stack_dir=$(dirname "$compose_file")
    local stack_name
    stack_name=$(basename "$stack_dir")

    if [[ -n "$TARGET_STACK" && "$stack_name" != "$TARGET_STACK" ]]; then
        return
    fi

    log_section "Stack: ${stack_name}"
    log "Compose file: $compose_file"

    # Pull new images
    log "Pulling images for ${stack_name}..."
    if $DRY_RUN; then
        log "[DRY RUN] Would run: docker compose --project-directory ${stack_dir} pull"
    else
        docker compose --project-directory "$stack_dir" pull 2>&1 | tee -a "$LOG_FILE"
    fi

    # Recreate containers
    log "Recreating containers for ${stack_name}..."
    if $DRY_RUN; then
        log "[DRY RUN] Would run: docker compose --project-directory ${stack_dir} up -d --remove-orphans"
    else
        docker compose --project-directory "$stack_dir" up -d --remove-orphans 2>&1 | tee -a "$LOG_FILE"
    fi

    # Brief health check — wait 10s and check container states
    if ! $DRY_RUN; then
        sleep 10
        local states unhealthy
        if ! states=$(docker compose --project-directory "$stack_dir" ps -a \
            --format '{{.Name}} {{.State}} {{.ExitCode}} {{.Health}}' 2>/dev/null); then
            warn "Could not read container states for ${stack_name}"
            return
        fi
        # Fine: running and not unhealthy, or a one-shot container that exited cleanly
        unhealthy=$(awk 'NF && !($2 == "running" && $4 != "unhealthy") && !($2 == "exited" && $3 == 0)' <<< "$states")

        if [[ -n "$unhealthy" ]]; then
            warn "Possible unhealthy containers in ${stack_name}:"$'\n'"$unhealthy"
        else
            log "All containers in ${stack_name} appear healthy"
        fi
    fi
}

# ============================================================
# Update standalone (non-compose) containers
# ============================================================
update_standalone() {
    log_section "Standalone Containers"

    # Find containers not managed by compose
    local standalone
    standalone=$(docker ps --format '{{.Names}} {{.Label "com.docker.compose.project"}}' 2>/dev/null \
        | awk 'NF == 1 {print $1}' || true)

    if [[ -z "$standalone" ]]; then
        log "No standalone containers found"
        return
    fi

    for ct_name in $standalone; do
        local image
        image=$(docker inspect --format '{{.Config.Image}}' "$ct_name" 2>/dev/null || continue)
        log "Pulling image for standalone container: ${ct_name} (${image})"

        if $DRY_RUN; then
            log "[DRY RUN] Would pull: $image"
            continue
        fi

        local old_id
        old_id=$(docker inspect --format '{{.Image}}' "$ct_name" 2>/dev/null)

        if ! docker pull "$image" 2>&1 | tee -a "$LOG_FILE"; then
            warn "Could not pull ${image} for ${ct_name}"
            continue
        fi

        local new_id
        new_id=$(docker inspect --format '{{.Id}}' "$image" 2>/dev/null)

        if [[ "$old_id" != "$new_id" ]]; then
            log "New image pulled for: $ct_name"
            warn "Standalone container ${ct_name} has a new image. Recreate it by hand to use it (no compose file; a restart is not enough)"
        else
            log "No change: $ct_name is already on latest image"
        fi
    done
}

# ============================================================
# Prune old images
# ============================================================
prune_images() {
    if ! $PRUNE; then
        log "Skipping image prune (--no-prune)"
        return
    fi

    log_section "Pruning Dangling Images"
    local freed
    if $DRY_RUN; then
        log "[DRY RUN] Would remove dangling images"
    else
        freed=$(docker image prune -f 2>&1 | tail -1 | tee -a "$LOG_FILE")
        log "Pruned: $freed"
    fi
}

# ============================================================
# Summary
# ============================================================
print_summary() {
    log_section "Container Status Summary"
    if ! $DRY_RUN; then
        docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Image}}" 2>/dev/null \
            | tee -a "$LOG_FILE"
    fi
}

# ============================================================
# Main
# ============================================================
main() {
    log "Docker: $(docker --version 2>/dev/null)"
    log "Compose dir: $COMPOSE_DIR"

    local stacks
    stacks=$(find_stacks)

    if [[ -n "$TARGET_STACK" ]]; then
        grep -qF "/${TARGET_STACK}/" <<< "$stacks" || die "Stack not found: $TARGET_STACK"
    fi

    if [[ -z "$stacks" ]]; then
        log "No compose stacks found in $COMPOSE_DIR"
    else
        local count
        count=$(echo "$stacks" | wc -l)
        log "Found ${count} compose stack(s)"
        while IFS= read -r stack_file; do
            update_compose_stack "$stack_file"
        done <<< "$stacks"
    fi

    update_standalone
    prune_images
    print_summary
}

main
