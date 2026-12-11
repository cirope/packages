#!/usr/bin/env bash
# Builds Hullop's signed apt and dnf repositories from a directory of
# .deb and .rpm packages, with an install script for each product in it.
# The publish workflow runs it and serves the result on GitHub Pages;
# scripts/test.sh runs it against real package managers.
#
#   KEY=<signing key> scripts/build.sh <packages dir> <site dir> <site url>
#
# KEY names the signing key in gpg's keyring. Needs apt-ftparchive
# (apt-utils), createrepo_c, rpmsign (rpm) and gpg.
#
# The repositories serve only the packages given, each product's latest
# release: GitHub Pages caps a site at 1 GB, so there are no older versions
# to pin or roll back to.
set -euo pipefail

if [ $# -ne 3 ] || [ -z "${KEY:-}" ]; then
	echo "usage: KEY=<signing key> $0 <packages dir> <site dir> <site url>" >&2
	exit 2
fi
root=$(cd "$(dirname "$0")/.." && pwd)
pkgs=$(cd "$1" && pwd)
site=$2
url=${3%/}

shopt -s nullglob
debs=("$pkgs"/*.deb)
rpms=("$pkgs"/*.rpm)
if [ ${#debs[@]} -eq 0 ] || [ ${#rpms[@]} -eq 0 ]; then
	echo "$0: no .deb or no .rpm in $pkgs" >&2
	exit 1
fi

sign() { gpg --batch --yes --local-user "$KEY" "$@"; }

products() {
	for pkg in "${debs[@]}" "${rpms[@]}"; do
		basename "$pkg" | cut -d_ -f1
	done | sort -u
}

export_public_key() {
	gpg --batch --export --armor "$KEY" >"$site/hullop.asc"
	gpg --batch --export "$KEY" >"$site/hullop.gpg"
}

write_install_scripts() {
	for product in $(products); do
		mkdir -p "$site/$product"
		sed -e "s|@URL@|$url|g" -e "s|@PRODUCT@|$product|g" \
			"$root/templates/install.sh" >"$site/$product/install.sh"
	done
}

build_apt_repository() {
	mkdir -p "$site/apt/pool"
	cp "${debs[@]}" "$site/apt/pool/"
	(
		cd "$site/apt"
		for arch in amd64 arm64; do
			dir=dists/stable/main/binary-$arch
			mkdir -p "$dir"
			apt-ftparchive --arch "$arch" packages pool >"$dir/Packages"
			gzip -9kn "$dir/Packages"
		done
		apt-ftparchive \
			-o APT::FTPArchive::Release::Origin=Hullop \
			-o APT::FTPArchive::Release::Label=Hullop \
			-o APT::FTPArchive::Release::Suite=stable \
			-o APT::FTPArchive::Release::Codename=stable \
			-o APT::FTPArchive::Release::Architectures="amd64 arm64" \
			-o APT::FTPArchive::Release::Components=main \
			release dists/stable >Release.tmp
		mv Release.tmp dists/stable/Release
		sign --clearsign --output dists/stable/InRelease dists/stable/Release
		sign --armor --detach-sign --output dists/stable/Release.gpg dists/stable/Release
	)
}

build_rpm_repository() {
	mkdir -p "$site/rpm"
	cp "${rpms[@]}" "$site/rpm/"
	rpmsign --define "_gpg_name $KEY" --define "__gpg $(command -v gpg)" --addsign "$site"/rpm/*.rpm >/dev/null
	createrepo_c --quiet "$site/rpm"
	sign --armor --detach-sign --output "$site/rpm/repodata/repomd.xml.asc" "$site/rpm/repodata/repomd.xml"
	cat >"$site/rpm/hullop.repo" <<EOF
[hullop]
name=Hullop
baseurl=$url/rpm
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=$url/hullop.asc
EOF
}

redirect_browsers_to_readme() {
	for dir in "$site" "$site/apt" "$site/rpm"; do
		cat >"$dir/index.html" <<'HTML'
<!doctype html>
<meta charset="utf-8">
<title>Hullop packages</title>
<meta http-equiv="refresh" content="0; url=https://github.com/cirope/packages#readme">
<p>Install instructions: <a href="https://github.com/cirope/packages#readme">github.com/cirope/packages</a>.</p>
HTML
	done
}

rm -rf "$site"
mkdir -p "$site"
site=$(cd "$site" && pwd)

export_public_key
write_install_scripts
build_apt_repository
build_rpm_repository
redirect_browsers_to_readme
