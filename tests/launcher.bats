#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    TMP_DIR="$(mktemp -d)"
}

teardown() {
    rm -rf "$TMP_DIR"
}

load_launcher() {
    export LINUX_OPTIMIZER_LIB_ONLY=1
    # shellcheck disable=SC1090
    source "$REPO_ROOT/linux-optimizer.sh"
}

@test "launcher --help exits 0 without root" {
    run "$REPO_ROOT/linux-optimizer.sh" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"--dry-run"* ]]
    [[ "$output" == *"--rollback"* ]]
    [[ "$output" == *"--dns-dot"* ]]
    [[ "$output" == *"general-server"* ]]
}

@test "launcher rejects unknown option and invalid profile/ssh-forwarding" {
    run "$REPO_ROOT/linux-optimizer.sh" --definitely-unknown
    [ "$status" -eq 64 ]

    run "$REPO_ROOT/linux-optimizer.sh" --profile=nope
    [ "$status" -eq 64 ]

    run "$REPO_ROOT/linux-optimizer.sh" --ssh-forwarding=maybe
    [ "$status" -eq 64 ]
}

@test "valid_ipv4 rejects leading zeros and out-of-range octets" {
    load_launcher
    valid_ipv4 "1.1.1.2"
    valid_ipv4 "10.202.10.202"
    ! valid_ipv4 "01.2.3.4"
    ! valid_ipv4 "256.1.1.1"
    ! valid_ipv4 "1.2.3"
}

@test "is_sinkhole_ip and _answer_has_address filter censorship sinkholes" {
    load_launcher
    is_sinkhole_ip "10.10.34.35"
    is_sinkhole_ip "10.10.34.36"
    is_sinkhole_ip "0.0.0.0"
    is_sinkhole_ip "127.0.0.1"
    is_sinkhole_ip "::"
    is_sinkhole_ip "::1"
    ! is_sinkhole_ip "1.1.1.1"
    ! is_sinkhole_ip "93.184.216.34"
    ! is_sinkhole_ip "2606:2800:220:1:248:1893:25c8:1946"

    ! _answer_has_address $'10.10.34.35\n10.10.34.36'
    ! _answer_has_address "0.0.0.0"
    _answer_has_address "93.184.216.34"
    _answer_has_address "2606:2800:220:1:248:1893:25c8:1946"
}

@test "parse_dns_choice handles presets, IR flag, custom DoT, and IPv6-only" {
    load_launcher

    DNS_CHOICE=2
    DNS_LIST=$(get_dns_list "$DNS_CHOICE")
    parse_dns_choice
    [ "$DNS_IS_IR" -eq 0 ]
    [[ "$DOT_PAIRS" == *"1.1.1.2=security.cloudflare-dns.com"* ]]

    DNS_CHOICE=8
    DNS_LIST=$(get_dns_list "$DNS_CHOICE")
    parse_dns_choice
    [ "$DNS_IS_IR" -eq 1 ]
    [ -z "$DOT_PAIRS" ]

    DNS_CHOICE=15
    OPT_DNS_V4="1.1.1.1 8.8.8.8"
    OPT_DNS_V6=""
    OPT_DNS_DOT="one.one.one.one,dns.google"
    parse_dns_choice
    [ "$DNS_V4" = "1.1.1.1 8.8.8.8" ]
    [ "$DOT_PAIRS" = "1.1.1.1=one.one.one.one 8.8.8.8=dns.google" ]

    OPT_DNS_V4=""
    OPT_DNS_V6="2606:4700:4700::1111 2001:4860:4860::8888"
    OPT_DNS_DOT="one.one.one.one dns.google"
    parse_dns_choice
    [ -z "$DNS_V4" ]
    [ "$DNS_V6" = "2606:4700:4700::1111 2001:4860:4860::8888" ]
    [ "$DOT_PAIRS" = "2606:4700:4700::1111=one.one.one.one 2001:4860:4860::8888=dns.google" ]
}

@test "sha256_matches is case-insensitive and lookup_sha256_in_sums parses formats" {
    load_launcher
    local h="b3f1435fddd6006645d66c42e8227dd996fd93838c2c7dca0a58d6f33697de6f"
    sha256_matches "$h" "${h^^}"
    ! sha256_matches "$h" "0000000000000000000000000000000000000000000000000000000000000000"

    printf '%s  scripts/ubuntu-optimizer.sh\n' "$h" > "$TMP_DIR/SHA256SUMS"
    run lookup_sha256_in_sums "$TMP_DIR/SHA256SUMS" "ubuntu-optimizer.sh"
    [ "$status" -eq 0 ]
    [ "$output" = "$h" ]

    printf '%s *./ubuntu-optimizer.sh\n' "${h^^}" > "$TMP_DIR/SHA256SUMS2"
    run lookup_sha256_in_sums "$TMP_DIR/SHA256SUMS2" "ubuntu-optimizer.sh"
    [ "$status" -eq 0 ]
    [ "$output" = "$h" ]

    run release_sha256sums_url "v2.1.0"
    [ "$status" -eq 0 ]
    [[ "$output" == *"/releases/download/v2.1.0/SHA256SUMS" ]]

    ! release_sha256sums_url "main"
    ! release_sha256sums_url "abc1234"
}

@test "build_optimizer_args forwards flags safely" {
    load_launcher
    OPT_ASSUME_YES=1
    OPT_PROFILE="general-server"
    OPT_SWAP_SIZE="4G"
    OPT_SSH_FORWARDING="no"
    OPT_DRY_RUN=1
    OPT_REBOOT=0
    run build_optimizer_args
    [ "$status" -eq 0 ]
    [[ "$output" == *"--all"* ]]
    [[ "$output" == *"general-server"* ]]
    [[ "$output" == *"4G"* ]]
    [[ "$output" == *"--ssh-forwarding"* ]]
    [[ "$output" == *"no"* ]]
    [[ "$output" == *"--dry-run"* ]]
    [[ "$output" == *"--no-reboot"* ]]

    OPT_ROLLBACK=1
    OPT_REMOVE_SWAP=1
    run build_optimizer_args
    [ "$status" -eq 0 ]
    [[ "$output" == *"--rollback"* ]]
    [[ "$output" == *"--remove-swap"* ]]
}

@test "dns_effective_matches_selected matches plain and SNI entries" {
    load_launcher
    DNS_V4="1.1.1.2 1.0.0.2"
    DNS_V6=""
    dns_effective_matches_selected "1.1.1.2#security.cloudflare-dns.com 8.8.8.8"
    dns_effective_matches_selected "1.0.0.2"
    ! dns_effective_matches_selected "8.8.8.8 9.9.9.9"
}

@test "append_line_safe inserts newline and atomic_write_file sets mode" {
    load_launcher
    printf '127.0.0.1 localhost' > "$TMP_DIR/hosts"
    append_line_safe "$TMP_DIR/hosts" "127.0.1.1 testbox"
    [ "$(wc -l < "$TMP_DIR/hosts")" -eq 2 ]
    [ "$(sed -n '2p' "$TMP_DIR/hosts")" = "127.0.1.1 testbox" ]

    printf 'hello\n' | atomic_write_file "$TMP_DIR/out.conf" 600
    [ "$(cat "$TMP_DIR/out.conf")" = "hello" ]
    [ "$(stat -c %a "$TMP_DIR/out.conf")" = "600" ]
}

@test "launcher --dry-run runs end-to-end without root or modifications" {
    run "$REPO_ROOT/linux-optimizer.sh" \
        --dry-run --dns=2 --timezone=Asia/Tehran --profile=general-server --swap-size=4G --no-optimizer
    [ "$status" -eq 0 ]
    [[ "$output" == *"MODE: DRY-RUN"* ]]
    [[ "$output" == *"Dry-run completed"* ]]
}
