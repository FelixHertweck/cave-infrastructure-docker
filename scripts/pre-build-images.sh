#!/bin/bash

# pre-build-images.sh - Pre-build setup for CAVE Infrastructure
#
# Prepares the OpenStack environment before running packer builds:
#   1. Sets up required security groups and rules
#   2. Downloads, extracts and uploads base cloud images

set -e

# ─────────────────────────────────────────────
#  COLORS & OUTPUT HELPERS
# ─────────────────────────────────────────────

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

print_header() {
    echo -e "\n${BLUE}╔════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${BLUE}║        CAVE Infrastructure - Pre-Build Setup               ║${NC}"
    echo -e "${BLUE}╚════════════════════════════════════════════════════════════╝${NC}\n"
}

print_error()   { echo -e "${RED}✗ ERROR: $1${NC}" >&2; }
print_success() { echo -e "${GREEN}✓ $1${NC}"; }
print_info()    { echo -e "${YELLOW}ℹ $1${NC}"; }
print_warning() { echo -e "${YELLOW}⚠ WARNING: $1${NC}"; }


# ═════════════════════════════════════════════
#  MAIN FLOW
# ═════════════════════════════════════════════

main() {
    print_header
    check_openstack_auth
    setup_security_group_rules
    download_images_to_openstack
    print_success "Pre-build setup completed successfully."
}


# ═════════════════════════════════════════════
#  FUNCTIONS
# ═════════════════════════════════════════════

# ── OpenStack Auth ───────────────────────────

check_openstack_auth() {
    print_info "Checking OpenStack authentication..."

    if [ -f /.openrc ]; then
        print_info "Sourcing OpenStack credentials from /.openrc..."
        set -a
        source /.openrc
        set +a
    fi

    if [ -z "$OS_AUTH_URL" ] || [ -z "$OS_PASSWORD" ]; then
        print_error "OpenStack credentials are not set."
        print_info "Please ensure your .openrc or .env file is properly mapped and sourced."
        exit 1
    fi

    if ! openstack image list --limit 1 &>/dev/null; then
        print_error "OpenStack CLI cannot establish a connection. Check your credentials."
        exit 1
    fi

    PROJECT_ID=$(openstack token issue -f value -c project_id) \
        || { print_error "Cannot determine the current project ID."; exit 1; }
    if [ -z "$PROJECT_ID" ]; then
        print_error "Current OpenStack token is not scoped to a project (empty project_id)."
        exit 1
    fi

    print_success "OpenStack authentication successful"
}

# ── Security Groups ──────────────────────────

# project_sg_id NAME: ID of security group NAME in the current project.
# Lookup by ID, not name: an admin sees the groups of all projects, so "default" is ambiguous.
project_sg_id() {
    local raw ids count
    if ! raw=$(openstack security group list --project "$PROJECT_ID" -f value -c ID -c Name); then
        print_error "Failed to list security groups for project $PROJECT_ID"
        return 1
    fi
    ids=$(printf '%s\n' "$raw" \
        | SG_NAME="$1" awk '{ i = index($0, " "); if (i > 0 && substr($0, i + 1) == ENVIRON["SG_NAME"]) print substr($0, 1, i - 1) }')
    count=$(printf '%s' "$ids" | grep -c . || true)
    if [ "$count" -gt 1 ]; then
        print_error "More than one security group '$1' in project $PROJECT_ID"
        return 1
    fi
    printf '%s' "$ids"
}

# ensure_rule SG_ID RULE_ARGS...: create an ingress rule; an existing identical rule is fine
ensure_rule() {
    local sg=$1 out
    shift
    if out=$(openstack security group rule create --ingress "$@" "$sg" 2>&1); then
        print_success "Rule added: $*"
    elif grep -qi "already exists" <<< "$out"; then
        print_success "Rule exists: $*"
    else
        print_error "Failed to add rule ($*) to security group $sg: $out"
        return 1
    fi
}

setup_security_group_rules() {
    print_info "Ensuring required security groups exist..."

    local open_id default_id
    open_id=$(project_sg_id open) || exit 1
    if [ -z "$open_id" ]; then
        print_info "Creating 'open' security group..."
        open_id=$(openstack security group create open -f value -c id) \
            || { print_error "Failed to create 'open' security group"; exit 1; }
    else
        print_success "Security group 'open' already exists"
    fi

    default_id=$(project_sg_id default) || exit 1
    if [ -z "$default_id" ]; then
        print_error "No 'default' security group in project $PROJECT_ID"
        exit 1
    fi

    print_info "Configuring 'open' security group rules (all traffic)..."
    ensure_rule "$open_id" --protocol icmp || exit 1
    ensure_rule "$open_id" --protocol tcp --dst-port 1:65535 || exit 1
    ensure_rule "$open_id" --protocol udp --dst-port 1:65535 || exit 1

    print_info "Ensuring 'default' security group allows SSH and ICMP..."
    ensure_rule "$default_id" --protocol icmp || exit 1
    ensure_rule "$default_id" --protocol tcp --dst-port 22:22 || exit 1

    print_success "Security group rules configured"
}

# ── Image Download & Upload ──────────────────

download_images_to_openstack() {
    local KALI_URL="https://kali.download/cloud-images/kali-2026.1/kali-linux-2026.1-cloud-genericcloud-amd64.tar.xz"
    local IMAGE_NAME="kali-linux-2026.1"
    local ARCHIVE_NAME
    ARCHIVE_NAME=$(basename "$KALI_URL")
    local WORK_DIR
    WORK_DIR=$(mktemp -d /tmp/cave-kali-XXXXXX)

    print_info "Working directory: $WORK_DIR"

    # ── Download ─────────────────────────────
    print_info "Downloading $ARCHIVE_NAME ..."
    if ! wget --progress=bar:force:noscroll -O "$WORK_DIR/$ARCHIVE_NAME" "$KALI_URL"; then
        print_error "Download failed: $KALI_URL"
        rm -rf "$WORK_DIR"
        exit 1
    fi
    print_success "Download complete: $ARCHIVE_NAME"

    # ── Extract ──────────────────────────────
    print_info "Extracting $ARCHIVE_NAME ..."
    tar -xf "$WORK_DIR/$ARCHIVE_NAME" -C "$WORK_DIR"
    print_success "Extraction complete"

    # ── Find extracted raw image ──────────────
    local RAW_IMAGE
    RAW_IMAGE=$(find "$WORK_DIR" -type f \( -name "*.qcow2" -o -name "*.img" -o -name "*.raw" \) | head -n 1)

    if [ -z "$RAW_IMAGE" ]; then
        print_error "No disk image (.qcow2, .img, or .raw) found after extraction."
        rm -rf "$WORK_DIR"
        exit 1
    fi

    print_success "Found image file: $(basename "$RAW_IMAGE")"

    # ── Convert to QCOW2 (if raw) ────────────
    local IMAGE_FILE="$RAW_IMAGE"
    if [[ "$RAW_IMAGE" == *.raw ]]; then
        local QCOW2_IMAGE="${RAW_IMAGE%.raw}.qcow2"
        print_info "Converting RAW image to compressed QCOW2..."
        if ! qemu-img convert -f raw -O qcow2 -c "$RAW_IMAGE" "$QCOW2_IMAGE"; then
            print_error "Failed to convert RAW image to QCOW2"
            rm -rf "$WORK_DIR"
            exit 1
        fi
        print_success "Conversion complete"
        rm -f "$RAW_IMAGE"
        IMAGE_FILE="$QCOW2_IMAGE"
    fi

    # ── Upload ───────────────────────────────
    upload_image "$IMAGE_FILE" "$IMAGE_NAME"

    # ── Cleanup ──────────────────────────────
    print_info "Cleaning up temporary files..."
    rm -rf "$WORK_DIR"
    print_success "Temporary files removed"
}

upload_image() {
    local IMAGE_PATH="$1"
    local IMAGE_NAME="$2"
    local FILENAME
    FILENAME=$(basename "$IMAGE_PATH")
    local EXTENSION="${FILENAME##*.}"

    # Determine OpenStack disk format
    local DISK_FORMAT
    case "$EXTENSION" in
        qcow2) DISK_FORMAT="qcow2" ;;
        img)   DISK_FORMAT="raw"   ;;
        raw)   DISK_FORMAT="raw"   ;;
        *)     DISK_FORMAT="raw"   ;;
    esac

    print_info "Image name   : $IMAGE_NAME"
    print_info "Disk format  : $DISK_FORMAT"
    print_info "Image size   : $(du -h "$IMAGE_PATH" | cut -f1)"

    # Check if image already exists in the current project (lookup by ID so admin doesn't hit ambiguity)
    print_info "Checking if image '$IMAGE_NAME' already exists in OpenStack..."
    local raw_images existing_image_ids foreign_image_ids
    if ! raw_images=$(openstack image list --name "$IMAGE_NAME" --long -f value -c ID -c Project); then
        print_error "Failed to list OpenStack images"
        exit 1
    fi
    existing_image_ids=$(printf '%s\n' "$raw_images" \
        | awk -v p="$PROJECT_ID" '$2 == p {print $1}')
    foreign_image_ids=$(printf '%s\n' "$raw_images" \
        | awk -v p="$PROJECT_ID" 'NF && $2 != p {print $1}')

    # Same name in another visible project: lookups by name (packer source_image_name) become ambiguous
    if [ -n "$foreign_image_ids" ]; then
        print_warning "Image name '$IMAGE_NAME' is also used by other projects (IDs: ${foreign_image_ids//$'\n'/ }). Lookups by name may be ambiguous."
    fi

    if [ -n "$existing_image_ids" ]; then
        print_warning "An image named '$IMAGE_NAME' already exists in project $PROJECT_ID!"
        read -p "Overwrite it? (y/N): " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            print_info "Skipping upload of $IMAGE_PATH"
            return
        fi
        print_info "Deleting existing image..."
        local img_id
        while IFS= read -r img_id; do
            [ -n "$img_id" ] || continue
            openstack image delete "$img_id"
        done <<< "$existing_image_ids"
        print_success "Existing image deleted"
    fi

    # Upload
    print_info "Uploading image to OpenStack (this may take a while)..."
    openstack image create \
        --file            "$IMAGE_PATH" \
        --disk-format     "$DISK_FORMAT" \
        --container-format bare \
        --property os_type=linux \
        --property hw_disk_bus=virtio \
        --property hw_vif_model=virtio \
        "$IMAGE_NAME"

    print_success "Image '$IMAGE_NAME' successfully uploaded to OpenStack!"
}


# ─────────────────────────────────────────────
main "$@"