#!/bin/bash

# Download the PHP agent tar file, verify its signature, and extract it into the current directory.
# A version from first_signed_version on (release-data of the agent repository) must have a valid signature made by the
# listed tarball key; an older version has no signature and is extracted without the check.

set -eo pipefail

libc=$1
version=$2

if [ -z "$libc" ]; then
  echo "'libc' argument not supplied. Defaulting to 'gnu'"
  libc="gnu"
elif [[ ! $libc =~ ^(musl|gnu)$ ]]; then
  echo "error: invalid 'libc' argument provided: ${libc}. Exiting."
  exit 1
fi

if [ -z "$version" ]; then
  latest=$(wget -c https://download.newrelic.com/php_agent/release/ -O - | grep newrelic-php5 | cut -d '-' -f 3 | sed -n 1p)
  url="https://download.newrelic.com/php_agent/release/newrelic-php5-${latest}-linux"
else
  url="https://download.newrelic.com/php_agent/archive/${version}/newrelic-php5-${version}-linux"
fi

if [ "$libc" = 'musl' ]; then
  url+="-musl.tar.gz"
else
  url+=".tar.gz"
fi

data_url=https://raw.githubusercontent.com/newrelic/newrelic-php-agent/main/release-data
file=$(basename "$url")
agent_version=${file#newrelic-php5-}
agent_version=${agent_version%%-linux*}

work=$(mktemp -d)
# gpg starts an agent that removes its sockets when it stops: stop it first, and never fail the build over the cleanup
trap 'gpgconf --kill all 2> /dev/null || true; rm -rf "$work" || true' EXIT

fail() {
  echo "error: $*" >&2
  exit 1
}

# version_ge <a> <b>: the first three numbers of a are at or above those of b
version_ge() {
  local a1 a2 a3 b1 b2 b3
  IFS=. read -r a1 a2 a3 _ <<< "$1"
  IFS=. read -r b1 b2 b3 _ <<< "$2"
  [ "$a1" -ne "$b1" ] && { [ "$a1" -gt "$b1" ]; return; }
  [ "$a2" -ne "$b2" ] && { [ "$a2" -gt "$b2" ]; return; }
  [ "${a3:-0}" -ge "${b3:-0}" ]
}

wget -q "$url" -O "$work/$file" || fail "cannot download $url"
wget -q "$data_url/signing-key-fingerprints.json" -O "$work/fingerprints.json" || fail "cannot download the signing key data"

first_signed=$(jq -r '.first_signed_version // empty' "$work/fingerprints.json")
[[ $first_signed =~ ^[0-9]+(\.[0-9]+)+$ ]] || fail "no valid first_signed_version in the signing key data"

# A version is signed if it is at or above first_signed_version
if version_ge "$agent_version" "$first_signed"; then
  fingerprint=$(jq -r '[.keys[] | select(.purpose == "tarball" and (.status // "active") == "active")][0].fingerprint // empty' "$work/fingerprints.json")
  key_url=$(jq -r '[.keys[] | select(.purpose == "tarball" and (.status // "active") == "active")][0].public_key_url // empty' "$work/fingerprints.json")
  [ -n "$fingerprint" ] && [ -n "$key_url" ] || fail "the signing key data lists no tarball key"

  wget -q "$url.asc" -O "$work/$file.asc" || fail "cannot download $url.asc: $file has no signature"
  wget -q "$key_url" -O "$work/key.public" || fail "cannot download the public key $key_url"

  # gpg must exit 0, and the primary key of the signature must be the listed key
  export GNUPGHOME="$work/gnupg"
  mkdir -m 700 "$GNUPGHOME"
  gpg --batch --import "$work/key.public" 2> /dev/null
  status=$(gpg --batch --status-fd 1 --verify "$work/$file.asc" "$work/$file" 2> /dev/null) || fail "the signature of $file is not valid"
  echo "$status" | awk -v f="$fingerprint" '$2 == "VALIDSIG" && $NF == f {found = 1} END {exit !found}' \
    || fail "the signature of $file was not made by the key $fingerprint"
  echo "signature of $file is valid for the key $fingerprint"

  # A signature covers the bytes, not the name: the first entry must be the folder named like the file
  first_entry=$(tar -tzf "$work/$file" | sed -n 1p)
  [ "$first_entry" = "${file%.tar.gz}/" ] || fail "the first entry of $file is '$first_entry', not '${file%.tar.gz}/'"
else
  echo "skipped the signature check of $agent_version: it is below $first_signed, the first signed version"
fi

tar -xz --strip-components 1 -f "$work/$file"
