#!/usr/bin/env bash
# Glue between the OliveTin panel (config.yaml, next to this file) and ansible/run.sh.
# OliveTin passes every form value as ONE argv entry (`exec:`, no shell); this script validates
# them, prints the equivalent command — so the panel doubles as documentation — and runs it.
#
#   olivetin/play.sh <playbook> [--mode preview|check|diff|apply] [--tags '["a","b"]']
#                               [--set '["var=true"]'] [--verbosity 0-4]
#
# Lists arrive as JSON arrays (OliveTin `checklist`), or empty when nothing is ticked.
# The default mode is `preview` (--list-tasks): nothing changes unless asked to.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

die() { echo "play.sh: $*" >&2; exit 2; }

# ["a","b"] → a,b — refusing anything that isn't a plain list of tags / var=true pairs.
json_list() {
	local csv
	csv="$(tr -d '[]" ' <<<"$1")"
	[[ -z "$csv" || "$csv" =~ ^[a-z0-9_=,-]+$ ]] || die "invalid list: $1"
	printf '%s' "$csv"
}

[[ $# -ge 1 ]] || die "missing playbook"
[[ "$1" =~ ^[a-z0-9-]+$ && -f "playbooks/$1.yml" ]] || die "unknown playbook: $1"
playbook="playbooks/$1.yml"
shift

mode=preview tags="" vars="" verbosity=0
while [[ $# -gt 0 ]]; do
	[[ $# -ge 2 ]] || die "missing value for $1"
	case "$1" in
		--mode) mode="$2" ;;
		--tags) tags="$(json_list "$2")" ;;
		--set) vars="$(json_list "$2")" ;;
		--verbosity) verbosity="$2" ;;
		*) die "unknown option: $1" ;;
	esac
	shift 2
done

args=("$playbook")
[[ -z "$tags" ]] || args+=(--tags "$tags")

IFS=, read -ra pairs <<<"$vars"
for pair in "${pairs[@]}"; do
	[[ "$pair" =~ ^[a-z0-9_]+=true$ ]] || die "invalid variable: $pair"
	args+=(-e "$pair")
done

case "$verbosity" in
	0) ;;
	[1-4]) args+=("-$(printf 'v%.0s' $(seq "$verbosity"))") ;;
	*) die "invalid verbosity: $verbosity" ;;
esac

# A preview never contacts the hosts, so it skips run.sh (no journal copy, metrics or annotation).
runner=./run.sh
case "$mode" in
	preview) runner=ansible-playbook; args+=(--list-tasks) ;;
	check) args+=(--check --diff) ;;
	diff) args+=(--diff) ;;
	apply) ;;
	*) die "invalid mode: $mode" ;;
esac

printf '$ cd ~/pi-infra/ansible && %s %s\n\n' "$runner" "${args[*]}"
exec "$runner" "${args[@]}"
