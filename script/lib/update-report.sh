#!/usr/bin/env bash
# Parsers for script/update-report. Sourced, never run; they read files and print
# lines, and touch neither the network nor the machine.

set -Eeuo pipefail

# catalogue_pins FILE: one "registry<TAB>package<TAB>version" line per catalogue
# entry. The package is the first argument after the launcher (npx or uvx) that is
# not a flag; any later argument, such as a URL, is ignored. A scoped name keeps its
# leading "@" because the version is split off at the LAST "@". A {name, url} entry,
# a remote server with no package, is "url<TAB>name<TAB>" with an empty version.
catalogue_pins() {
  jq -r '
    .[]
    | if has("url") then ["url", .name, ""]
      else
        .command as $c
        | ($c[0]) as $launcher
        | ([$c[1:][] | select(startswith("-") | not)] | first // "") as $spec
        | ($spec | capture("^(?<n>.+)@(?<v>[^@]+)$") // {n: $spec, v: ""}) as $p
        | [(if $launcher == "npx" then "npm" elif $launcher == "uvx" then "pypi" else $launcher end), $p.n, $p.v]
      end
    | @tsv
  ' "$1"
}

# mac_divergence LOCAL_CATALOGUE MAC_SETTINGS_JSON: the servers one side has and the
# other lacks. Each command is an ordered argument array compared as exact JSON, so
# a reordered file is not divergence but reordered arguments are. A Mac entry allowed
# by serverUrl instead of serverCommand is compared as {"serverUrl": ...}, never null,
# and so is a {name, url} entry here.
mac_divergence() {
  jq -nr --slurpfile here "$1" --slurpfile mac "$2" '
    ($here[0] | map(.command // {serverUrl: .url})) as $h
    | ($mac[0].allowedMcpServers | map(.serverCommand // {serverUrl})) as $m
    | (($h - $m)[] | "only here: " + tojson),
      (($m - $h)[] | "only on the Mac: " + tojson)
  '
}

# Module paths that are not github.com/owner/repo, or whose upstream moved.
workflow_module_repo() {
  case "$1" in
    mvdan.cc/sh/*) echo 'mvdan/sh' ;;
    github.com/zricethezav/gitleaks/*) echo 'gitleaks/gitleaks' ;;
    github.com/*)
      local rest="${1#github.com/}"
      local owner="${rest%%/*}"
      rest="${rest#*/}"
      echo "$owner/${rest%%/*}"
      ;;
    *) return 1 ;;
  esac
}

# workflow_pins DIR: "kind<TAB>name<TAB>version" for every pinned tool in DIR's
# workflows, first occurrence only (a repeated action is one pin).
workflow_pins() {
  local dir="$1" line module version name
  local file
  {
    for file in "$dir"/*.yml "$dir"/*.yaml; do
      [[ -f "$file" ]] || continue
      while IFS= read -r line; do
        [[ "$line" =~ ^[[:space:]]*# ]] && continue
        if [[ "$line" =~ go[[:space:]]+install[[:space:]]+([^[:space:]@]+)@(v[0-9][^[:space:]]*) ]]; then
          module="${BASH_REMATCH[1]}"
          version="${BASH_REMATCH[2]}"
          if name="$(workflow_module_repo "$module")"; then
            printf 'go\t%s\t%s\n' "$name" "$version"
          else
            printf 'go\t%s\t%s\n' "$module" "$version"
          fi
        elif [[ "$line" =~ (^|[[:space:]])CHEZMOI_VERSION=([0-9][^[:space:]\"\']*) ]]; then
          printf 'release\ttwpayne/chezmoi\t%s\n' "${BASH_REMATCH[2]}"
        elif [[ "$line" =~ uses:[[:space:]]+([A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+)@([0-9a-f]{40})[[:space:]]+#[[:space:]]*(v[0-9][^[:space:]]*) ]]; then
          name="${BASH_REMATCH[1]}"
          printf 'action\t%s\t%s\n' "$name" "${BASH_REMATCH[3]}"
        fi
      done <"$file"
    done
  } | awk '!seen[$0]++'
}

# version_newer A B: succeeds when B is a newer version than A. Numeric dot-compare;
# a leading "v" is ignored. A "-suffix" (1.2.3-rc1) marks a prerelease: it is not newer
# than its own base, and the base is newer than it.
version_newer() {
  local a="${1#v}" b="${2#v}" top
  local a_base="${a%%-*}" b_base="${b%%-*}"
  [[ "$a" != "$b" ]] || return 1
  if [[ "$a_base" == "$b_base" ]]; then
    # Same base: only a prerelease -> final release counts as newer.
    [[ "$a" == *-* && "$b" != *-* ]]
    return
  fi
  top="$(printf '%s\n%s\n' "$a_base" "$b_base" | sort -V | tail -n 1)"
  [[ "$top" == "$b_base" ]]
}

# pin_retired REGISTRY PIN METADATA_FILE: prints why the registry has withdrawn PIN, or
# nothing. npm: a non-empty versions[PIN].deprecated, as "deprecated on npm: <message>".
# PyPI: any file of releases[PIN] with yanked true, as "yanked on PyPI" plus its
# yanked_reason when it has one. A withdrawn pin is stale whatever version_newer says: a
# package that changes its version scheme (2026.7.4 -> 2.2.0) compares lower numerically.
pin_retired() {
  case "$1" in
    npm)
      jq -r --arg v "$2" '
        .versions[$v].deprecated? // empty
        | select(type == "string" and length > 0)
        | "deprecated on npm: " + gsub("\\s+"; " ")
      ' "$3"
      ;;
    pypi)
      jq -r --arg v "$2" '
        [.releases[$v][]? | select(.yanked == true)]
        | select(length > 0)
        | (.[0].yanked_reason // "" | gsub("\\s+"; " ")) as $why
        | "yanked on PyPI" + (if $why == "" then "" else ": " + $why end)
      ' "$3"
      ;;
    *) return 0 ;;
  esac
}
