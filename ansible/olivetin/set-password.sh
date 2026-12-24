#!/usr/bin/env bash
# Create/replace the OliveTin panel login: asks for a password and stores only its Argon2id
# hash in olivetin.env (gitignored). Needs the `argon2` package (sudo apt install argon2).
# If the service is already running: sudo systemctl restart OliveTin
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
command -v argon2 >/dev/null || { echo "argon2 not found: sudo apt install argon2" >&2; exit 1; }

read -rsp "New OliveTin password: " password; echo
read -rsp "Repeat it: " repeat; echo
[[ "$password" == "$repeat" ]] || { echo "passwords don't match" >&2; exit 1; }
[[ ${#password} -ge 12 ]] || { echo "use at least 12 characters: this panel controls the whole fleet" >&2; exit 1; }

# Same parameters OliveTin uses for its own hashes.
hash="$(printf '%s' "$password" | argon2 "$(openssl rand -hex 16)" -id -t 4 -m 16 -p 6 -l 32 -e)"
umask 077
printf 'OLIVETIN_PASSWORD_HASH=%s\n' "$hash" >olivetin.env
chmod 600 olivetin.env
echo "written: $PWD/olivetin.env"
