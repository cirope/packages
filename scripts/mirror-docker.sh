#!/usr/bin/env bash
# Downloads the Docker Engine packages that Mawida BP servers install, for
# each supported system and architecture, from download.docker.com. apt
# verifies them: Docker's signature on the index, then every package's
# SHA256. build.sh serves them, re-signed, from Hullop's repository.
#
#   scripts/mirror-docker.sh <dir> [<docker key>]
#
# Writes <dir>/<codename>/*.deb. The key defaults to mirror/docker.asc,
# Docker's key 9DC8 5822 9FC7 DD38 854A E2D8 8D81 803C 0EBF CD88.
set -euo pipefail

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
	echo "usage: $0 <dir> [<docker key>]" >&2
	exit 2
fi
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1"
dir=$(cd "$1" && pwd)
key=$(realpath "${2:-$root/mirror/docker.asc}")

systems=(ubuntu/resolute debian/trixie)
arches=(amd64 arm64)
packages=(docker-ce docker-ce-cli containerd.io)

download_verified() {
	distro=$1 codename=$2 arch=$3 dest=$4
	state=$(mktemp -d)
	mkdir -p "$state/lists/partial" "$state/cache/archives/partial" "$state/preferences.d" "$dest"
	echo "deb [arch=$arch signed-by=$key] https://download.docker.com/linux/$distro $codename stable" >"$state/sources.list"
	apt_options=(
		-o Dir::Etc::sourcelist="$state/sources.list" -o Dir::Etc::sourceparts=-
		-o Dir::State="$state" -o Dir::State::status=/dev/null
		-o Dir::Cache="$state/cache" -o Dir::Etc::preferences=/dev/null \
		-o Dir::Etc::PreferencesParts="$state/preferences.d"
		-o APT::Architecture="$arch" -o APT::Architectures="$arch"
		-o Debug::NoLocking=1 -o APT::Sandbox::User=root -qq
	)
	apt-get "${apt_options[@]}" update
	(cd "$dest" && apt-get "${apt_options[@]}" download "${packages[@]}")
	rm -rf "$state"
}

for system in "${systems[@]}"; do
	for arch in "${arches[@]}"; do
		download_verified "${system%/*}" "${system#*/}" "$arch" "$dir/${system#*/}"
	done
done
