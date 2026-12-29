#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    TMP_DIR="$(mktemp -d)"
}

teardown() {
    rm -rf "$TMP_DIR"
}

load_ubuntu() {
    export LINUX_OPTIMIZER_LIB_ONLY=1
    # shellcheck disable=SC1090
    source "$REPO_ROOT/scripts/ubuntu-optimizer.sh"
}

@test "ubuntu-optimizer --help exits 0 and documents v2.1.0 flags" {
    run "$REPO_ROOT/scripts/ubuntu-optimizer.sh" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"general-server"* ]]
    [[ "$output" == *"--dry-run"* ]]
    [[ "$output" == *"--rollback"* ]]
    [[ "$output" == *"--remove-swap"* ]]
    [[ "$output" == *"--reboot"* ]]
    [[ "$output" == *"--ssh-forwarding"* ]]
}

@test "ubuntu-optimizer --profile -h does not print help" {
    run "$REPO_ROOT/scripts/ubuntu-optimizer.sh" --profile -h
    [ "$status" -ne 0 ]
    [[ "$output" != *"Usage:"* ]]
}

@test "swap_size_to_mb and validate_swap_size handle units and reject bad sizes" {
    load_ubuntu
    [ "$(swap_size_to_mb 2G)" -eq 2048 ]
    [ "$(swap_size_to_mb 002g)" -eq 2048 ]
    [ "$(swap_size_to_mb 512M)" -eq 512 ]
    [ "$(swap_size_to_mb 1024K)" -eq 1 ]
    [ "$(swap_size_to_mb 4096)" -eq 4096 ]

    validate_swap_size "2G"
    validate_swap_size "4096M"
    validate_swap_size "512"
    validate_swap_size "1g"
    ! validate_swap_size "0"
    ! validate_swap_size "0G"
    ! validate_swap_size "0M"
    ! validate_swap_size "0K"
    ! validate_swap_size "-1G"
    ! validate_swap_size "abc"
    ! validate_swap_size "2T"
}

@test "managed_sysctl_failures handles hyphens and boundaries accurately" {
    load_ubuntu
    cat > "$TMP_DIR/99.conf" <<'EOF'
fs.file-max = 2097152
net.ipv4.tcp_mem = 8192 32768 65536
EOF
    cat > "$TMP_DIR/log.txt" <<'EOF'
sysctl: cannot stat /proc/sys/fs/file-max: No such file or directory
sysctl: permission denied on key /proc/sys/net/ipv4/tcp_mem_extra
EOF
    run managed_sysctl_failures "$TMP_DIR/log.txt" "$TMP_DIR/99.conf"
    [ "$status" -eq 0 ]
    [ "$output" = "fs.file-max" ]
}

@test "only_readonly_failures differentiates permission errors from missing keys" {
    load_ubuntu
    echo "sysctl: setting key 'net.core.somaxconn': Read-only file system" > "$TMP_DIR/ro.log"
    only_readonly_failures "$TMP_DIR/ro.log"

    echo "sysctl: cannot stat /proc/sys/net/core/foo: No such file or directory" > "$TMP_DIR/miss.log"
    ! only_readonly_failures "$TMP_DIR/miss.log"
}

@test "sysctl_optimizations generates valid non-duplicate configs for all profiles" {
    load_ubuntu
    sysctl() {
        if [ "${1:-}" = "-n" ]; then return 1; fi
        return 0
    }
    is_container() { return 1; }
    backup_file() { return 0; }
    SYS_PATH="$TMP_DIR/sysctl.conf"
    SYS_OPTIMIZER_PATH="$TMP_DIR/99-optimizer.conf"
    touch "$SYS_PATH"
    DRY_RUN=0

    local p
    for p in balanced general-server vpn-high-throughput vpn-low-latency conservative auto; do
        sysctl_optimizations "$p" >/dev/null
        [ -s "$SYS_OPTIMIZER_PATH" ]
        # No duplicate keys
        local dups
        dups=$(grep -v '^#' "$SYS_OPTIMIZER_PATH" | grep -v '^$' | cut -d= -f1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | sort | uniq -d)
        [ -z "$dups" ]
        if [ "$p" = "general-server" ] || [ "$p" = "conservative" ]; then
            ! grep -Eq '^net\.ipv4\.ip_forward[[:space:]]*=' "$SYS_OPTIMIZER_PATH"
            ! grep -Eq '^net\.ipv6\.conf\.all\.forwarding[[:space:]]*=' "$SYS_OPTIMIZER_PATH"
        else
            grep -Eq '^net\.ipv4\.ip_forward[[:space:]]*=[[:space:]]*1' "$SYS_OPTIMIZER_PATH"
            grep -Eq '^net\.ipv6\.conf\.all\.forwarding[[:space:]]*=[[:space:]]*1' "$SYS_OPTIMIZER_PATH"
        fi
    done
}

@test "ask_reboot never reboots under --yes unless ALLOW_REBOOT=1" {
    load_ubuntu
    local called="$TMP_DIR/rebooted"
    reboot() { touch "$called"; }
    reboot_required() { return 0; }
    FAILED_STEPS=()
    ASSUME_YES=1
    ALLOW_REBOOT=0
    DRY_RUN=0

    run ask_reboot
    [ "$status" -eq 0 ]
    [ ! -e "$called" ]
}

@test "inherited_parent_lock rejects spoofed marker and accepts open FD 9 / mkdir dir" {
    load_ubuntu
    LINUX_OPTIMIZER_LOCK_HELD=1
    LINUX_OPTIMIZER_LOCK_MODE=flock
    ! inherited_parent_lock 9>&-

    exec 9>"$TMP_DIR/lock"
    inherited_parent_lock
    exec 9>&-

    mkdir "$TMP_DIR/lock.d"
    LINUX_OPTIMIZER_LOCK_MODE=mkdir
    LINUX_OPTIMIZER_PARENT_LOCK_DIR="$TMP_DIR/lock.d"
    inherited_parent_lock
}

@test "append_line_safe adds newline before appending" {
    load_ubuntu
    printf '/dev/sda1 / ext4 defaults 0 1' > "$TMP_DIR/fstab"
    append_line_safe "$TMP_DIR/fstab" "/swapfile none swap sw,nofail 0 0"
    [ "$(wc -l < "$TMP_DIR/fstab")" -eq 2 ]
    [ "$(sed -n '2p' "$TMP_DIR/fstab")" = "/swapfile none swap sw,nofail 0 0" ]
}

@test "rollback_optimizer removes drop-ins and keeps swapfile unless REMOVE_SWAP=1" {
    load_ubuntu
    SYS_PATH="$TMP_DIR/sysctl.conf"
    SYS_OPTIMIZER_PATH="$TMP_DIR/99-sysctl.conf"
    SSH_PATH="$TMP_DIR/sshd_config"
    SSH_DROPIN_PATH="$TMP_DIR/00-ssh.conf"
    SSH_DROPIN_LEGACY="$TMP_DIR/99-ssh.conf"
    LIMITS_CONF="$TMP_DIR/99-limits.conf"
    SYSTEMD_SYSTEM_DROPIN="$TMP_DIR/sys-99.conf"
    SYSTEMD_USER_DROPIN="$TMP_DIR/user-99.conf"
    SWAP_PATH="$TMP_DIR/swapfile"

    touch "$SYS_PATH" "$SYS_OPTIMIZER_PATH" "$SSH_PATH" "$LIMITS_CONF" "$SYSTEMD_SYSTEM_DROPIN" "$SYSTEMD_USER_DROPIN" "$SWAP_PATH"
    echo "# Managed by Linux-Optimizer (v2.1.0)" > "$SSH_DROPIN_PATH"
    sysctl() { return 0; }
    systemctl() { return 0; }
    sshd() { return 0; }
    sshd_supports_dropin() { return 0; }
    swap_entry_active() { return 1; }
    DRY_RUN=0
    ASSUME_YES=1
    REMOVE_SWAP=0

    rollback_optimizer >/dev/null
    [ ! -e "$SYS_OPTIMIZER_PATH" ]
    [ ! -e "$SSH_DROPIN_PATH" ]
    [ ! -e "$LIMITS_CONF" ]
    [ ! -e "$SYSTEMD_SYSTEM_DROPIN" ]
    [ ! -e "$SYSTEMD_USER_DROPIN" ]
    [ -e "$SWAP_PATH" ]

    REMOVE_SWAP=1
    rollback_optimizer >/dev/null
    [ ! -e "$SWAP_PATH" ]
}

@test "ubuntu-optimizer --dry-run runs cleanly without root" {
    run "$REPO_ROOT/scripts/ubuntu-optimizer.sh" --dry-run --all --profile general-server --swap-size 4G
    [ "$status" -eq 0 ]
    [[ "$output" == *"MODE: DRY-RUN"* ]]
    [[ "$output" == *"Dry-run complete"* ]]
}
