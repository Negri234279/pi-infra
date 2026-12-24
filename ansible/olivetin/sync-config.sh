#!/usr/bin/env bash
# Publish config.yaml to the directory OliveTin reads. Run by deploy.sh when the config changes
# and by the service on every start.
#
# Why a copy: git replaces files by delete + create, and OliveTin stops watching its config for
# good once it sees the delete. An atomic rename is hot-reloaded every time, with no restart —
# a restart would kill a playbook launched from the panel.
set -euo pipefail

dest="${1:-/var/lib/olivetin}"
cd "$(dirname "${BASH_SOURCE[0]}")"
cp config.yaml "$dest/.config.yaml.new"
mv -f "$dest/.config.yaml.new" "$dest/config.yaml"
