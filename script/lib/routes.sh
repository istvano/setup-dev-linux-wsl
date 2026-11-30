#!/usr/bin/env bash
# IPv4 route arithmetic and `ip -4 route` parsing shared by script/docker-substrate and
# script/test-install, so both decide "does this subnet clash" the same way. Sourced, not
# run. Each function sets what it needs of IFS: common.sh narrows it to newline and tab.

# ipv4_int ADDRESS: print the address as an integer; 1 when it is not dotted-quad IPv4.
ipv4_int() {
  local IFS=. o1 o2 o3 o4 octet
  [[ "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  read -r o1 o2 o3 o4 <<<"$1"
  for octet in "$o1" "$o2" "$o3" "$o4"; do
    ((10#$octet <= 255)) || return 1
  done
  printf '%d\n' $(((10#$o1 << 24) | (10#$o2 << 16) | (10#$o3 << 8) | 10#$o4))
}

# cidr_prefix CIDR: print the prefix length; a bare address is a /32.
cidr_prefix() {
  local prefix=32
  [[ "$1" != */* ]] || prefix="${1#*/}"
  [[ "$prefix" =~ ^[0-9]{1,2}$ ]] || return 1
  ((10#$prefix <= 32)) || return 1
  printf '%d\n' $((10#$prefix))
}

# cidr_overlap A B: 0 when the two IPv4 ranges share an address, 1 when they do not,
# 2 when either is not IPv4. They overlap exactly when they agree on the shorter prefix.
cidr_overlap() {
  local a b pa pb p mask
  a="$(ipv4_int "${1%/*}")" || return 2
  b="$(ipv4_int "${2%/*}")" || return 2
  pa="$(cidr_prefix "$1")" || return 2
  pb="$(cidr_prefix "$2")" || return 2
  p=$((pa < pb ? pa : pb))
  mask=$(((0xFFFFFFFF << (32 - p)) & 0xFFFFFFFF))
  (((a & mask) == (b & mask)))
}

# route_dest LINE: print the destination of one `ip -4 route` line, and nothing for an
# empty line or a default route (0.0.0.0/0 overlaps everything, and Docker routes a bridge
# subnet more specifically anyway). Typed routes (blackhole, unreachable, prohibit, throw,
# unicast) carry the destination in the second field; a bare address is a /32.
route_dest() {
  local dest
  local -a fields
  IFS=' ' read -r -a fields <<<"$1"
  ((${#fields[@]} > 0)) || return 0
  dest="${fields[0]}"
  case "$dest" in
    blackhole | unreachable | prohibit | throw | unicast) dest="${fields[1]:-}" ;;
  esac
  [[ "$dest" != default && -n "$dest" ]] || return 0
  printf '%s\n' "$dest"
}

# route_cidrs ROUTES: print the destination of every route in ROUTES, one per line.
route_cidrs() {
  local line
  while IFS= read -r line; do
    route_dest "$line"
  done <<<"$1"
}
