#!/usr/bin/env bash
# Builds Hullop's signed apt and dnf repositories from a directory of
# .deb and .rpm packages, with an install script for each product in it.
# The publish workflow runs it and serves the result on GitHub Pages;
# scripts/test.sh runs it against real package managers.
#
#   KEY=<signing key> scripts/build.sh <packages dir> <site dir> <site url> [<mirror dir>]
#
# The apt suite "stable" serves the packages given. A mirror dir, as
# scripts/mirror-docker.sh writes it, adds a suite per system (resolute,
# trixie) with that system's packages and the given ones.
#
# KEY names the signing key in gpg's keyring. Needs apt-ftparchive
# (apt-utils), createrepo_c, rpmsign (rpm) and gpg.
#
# The repositories serve only the packages given, each product's latest
# release: GitHub Pages caps a site at 1 GB, so there are no older versions
# to pin or roll back to.
set -euo pipefail

if { [ $# -ne 3 ] && [ $# -ne 4 ]; } || [ -z "${KEY:-}" ]; then
	echo "usage: KEY=<signing key> $0 <packages dir> <site dir> <site url> [<mirror dir>]" >&2
	exit 2
fi
root=$(cd "$(dirname "$0")/.." && pwd)
pkgs=$(cd "$1" && pwd)
site=$2
url=${3%/}
mirror=${4:+$(cd "$4" && pwd)}

shopt -s nullglob
debs=("$pkgs"/*.deb)
rpms=("$pkgs"/*.rpm)
if [ ${#debs[@]} -eq 0 ] || [ ${#rpms[@]} -eq 0 ]; then
	echo "$0: no .deb or no .rpm in $pkgs" >&2
	exit 1
fi

mawidabp_default_registry=030650017690.dkr.ecr.us-east-1.amazonaws.com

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

mirrored_codenames() {
	[ -n "$mirror" ] || return 0
	for dir in "$mirror"/*/; do
		basename "$dir"
	done
}

write_suite() (
	suite=$1
	shift
	cd "$site/apt"
	for arch in amd64 arm64; do
		dir=dists/$suite/main/binary-$arch
		mkdir -p "$dir"
		for pool in "$@"; do
			apt-ftparchive --arch "$arch" packages "$pool"
		done >"$dir/Packages"
		gzip -9kn "$dir/Packages"
	done
	apt-ftparchive \
		-o APT::FTPArchive::Release::Origin=Hullop \
		-o APT::FTPArchive::Release::Label=Hullop \
		-o APT::FTPArchive::Release::Suite="$suite" \
		-o APT::FTPArchive::Release::Codename="$suite" \
		-o APT::FTPArchive::Release::Architectures="amd64 arm64" \
		-o APT::FTPArchive::Release::Components=main \
		release "dists/$suite" >Release.tmp
	mv Release.tmp "dists/$suite/Release"
	sign --clearsign --output "dists/$suite/InRelease" "dists/$suite/Release"
	sign --armor --detach-sign --output "dists/$suite/Release.gpg" "dists/$suite/Release"
)

write_mawidabp_installer() {
	mkdir -p "$site/mawidabp"
	awk -v sites="$root/mawidabp/sites.tsv" '
		$0 == "@SITES_TSV@" { while ((getline line < sites) > 0) print line; next }
		{ print }
	' "$root/mawidabp/install.sh" |
		sed -e "s|@URL@|$url|g" -e "s|@DEFAULT_REGISTRY@|$mawidabp_default_registry|g" \
			>"$site/mawidabp/install.sh"
}

sites_html() {
	language=$1 group=$2
	column=4
	[ "$language" = es ] && column=3
	packages_host=${url#*://}
	region=${mawidabp_default_registry#*.dkr.ecr.}
	awk -F '\t' -v group="$group" -v column="$column" -v packages="${packages_host%%/*}" \
		-v registry="$mawidabp_default_registry" -v region="${region%.amazonaws.com}" '
		function escape(text) {
			gsub(/&/, "\\&amp;", text)
			gsub(/</, "\\&lt;", text)
			gsub(/>/, "\\&gt;", text)
			return text
		}
		function fill(text) {
			gsub(/\{registry\}/, registry, text)
			gsub(/\{region\}/, region, text)
			gsub(/\{packages\}/, packages, text)
			return escape(text)
		}
		BEGIN { print "<ul>" }
		$1 == group { printf "\t<li><code>%s</code>: %s</li>\n", fill($2), fill($column) }
		END { print "</ul>" }
	' "$root/mawidabp/sites.tsv"
}

write_mawidabp_page() {
	mkdir -p "$site/mawidabp"
	while IFS= read -r line; do
		if [[ $line =~ ^@SITES:([a-z]+):([a-z]+)@$ ]]; then
			sites_html "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
		else
			printf '%s\n' "${line//@URL@/$url}"
		fi
	done <"$root/mawidabp/index.html" >"$site/mawidabp/index.html"
}

build_apt_repository() {
	mkdir -p "$site/apt/pool/main"
	cp "${debs[@]}" "$site/apt/pool/main/"
	for codename in $(mirrored_codenames); do
		mkdir -p "$site/apt/pool/$codename"
		cp "$mirror/$codename"/*.deb "$site/apt/pool/$codename/"
	done
	write_suite stable pool/main
	for codename in $(mirrored_codenames); do
		write_suite "$codename" "pool/$codename" pool/main
	done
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
write_mawidabp_installer
write_mawidabp_page
build_apt_repository
build_rpm_repository
redirect_browsers_to_readme
