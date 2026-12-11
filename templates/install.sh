#!/bin/sh
# Installs @PRODUCT@, the command-line client for Hullop's @PRODUCT@, the best
# way for this system:
#
#   curl -fsSL @URL@/@PRODUCT@/install.sh | sh
#
# Debian, Ubuntu, Fedora, RHEL, CentOS Stream and openSUSE get Hullop's
# signed package repository, so the usual system upgrade brings each new
# release. macOS gets Homebrew when it is there. Anywhere else, the release
# binary is checked against the release's checksums and put in
# /usr/local/bin. Running it again upgrades.
set -eu

URL=@URL@
PRODUCT=@PRODUCT@
RELEASES=https://github.com/cirope/$PRODUCT-cli/releases/latest/download

say() { printf '%s\n' "$*" >&2; }
die() {
	say "$PRODUCT install: $*"
	exit 1
}
has() { command -v "$1" >/dev/null 2>&1; }

fetch() {
	from=$1 to=$2
	if has curl; then
		curl -fsSL --proto-redir '=https' -o "$to" "$from"
	elif has wget; then
		wget -q -O "$to" "$from"
	else
		die "needs curl or wget"
	fi
}

as_root() {
	if [ "$(id -u)" = 0 ]; then
		"$@"
	elif has sudo; then
		sudo "$@"
	elif has doas; then
		doas "$@"
	else
		die "needs root, sudo or doas to run: $*"
	fi
}

arch() {
	case $(uname -m) in
	x86_64 | amd64) echo amd64 ;;
	aarch64 | arm64) echo arm64 ;;
	*) die "no $PRODUCT build for $(uname -m); see https://github.com/cirope/$PRODUCT-cli" ;;
	esac
}

sha256() {
	if has sha256sum; then
		sha256sum "$1" | awk '{ print $1 }'
	elif has shasum; then
		shasum -a 256 "$1" | awk '{ print $1 }'
	else
		die "needs sha256sum or shasum to check the download"
	fi
}

download_verified() {
	asset=$1 file=$2
	fetch "$RELEASES/$asset" "$file"
	fetch "$RELEASES/checksums.txt" "$file.checksums"
	want=$(awk -v f="$asset" '$2 == f { print $1 }' "$file.checksums")
	[ -n "$want" ] || die "$asset is not in the release's checksums"
	got=$(sha256 "$file")
	[ "$got" = "$want" ] || die "$asset does not match the release's checksum"
}

with_apt() {
	say "Adding Hullop's apt repository..."
	tmp=$(mktemp)
	fetch "$URL/hullop.gpg" "$tmp"
	as_root install -m 0644 "$tmp" /usr/share/keyrings/hullop.gpg
	rm -f "$tmp"
	echo "deb [signed-by=/usr/share/keyrings/hullop.gpg] $URL/apt stable main" |
		as_root tee /etc/apt/sources.list.d/hullop.list >/dev/null
	as_root apt-get update -qq -o Dir::Etc::sourcelist=sources.list.d/hullop.list \
		-o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0
	as_root env DEBIAN_FRONTEND=noninteractive apt-get install -qq -y "$PRODUCT"
	upgrade="sudo apt update && sudo apt upgrade"
}

with_dnf() {
	manager=$1
	say "Adding Hullop's $manager repository..."
	tmp=$(mktemp)
	fetch "$URL/rpm/hullop.repo" "$tmp"
	as_root install -m 0644 "$tmp" /etc/yum.repos.d/hullop.repo
	rm -f "$tmp"
	as_root "$manager" install -q -y "$PRODUCT"
	upgrade="sudo $manager upgrade"
}

with_zypper() {
	say "Adding Hullop's zypper repository..."
	if ! zypper --quiet repos hullop >/dev/null 2>&1; then
		as_root zypper --quiet addrepo "$URL/rpm/hullop.repo"
	fi
	as_root zypper --quiet --gpg-auto-import-keys --non-interactive install "$PRODUCT"
	upgrade="sudo zypper update"
}

with_apk() {
	say "Installing the Alpine package..."
	dir=$(mktemp -d)
	download_verified "${PRODUCT}_linux_$(arch).apk" "$dir/$PRODUCT.apk"
	as_root apk add --quiet --allow-untrusted "$dir/$PRODUCT.apk"
	rm -rf "$dir"
	upgrade="this script again"
}

with_brew() {
	say "Installing with Homebrew..."
	brew install --quiet "cirope/tap/$PRODUCT"
	upgrade="brew upgrade"
}

with_binary() {
	os=$1
	say "Installing the release binary to /usr/local/bin..."
	dir=$(mktemp -d)
	download_verified "${PRODUCT}_${os}_$(arch).tar.gz" "$dir/$PRODUCT.tar.gz"
	tar -xzf "$dir/$PRODUCT.tar.gz" -C "$dir" "$PRODUCT"
	as_root mkdir -p /usr/local/bin
	as_root install -m 0755 "$dir/$PRODUCT" "/usr/local/bin/$PRODUCT"
	rm -rf "$dir"
	upgrade="this script again"
}

main() {
	upgrade=
	case $(uname -s) in
	Darwin)
		if has brew; then with_brew; else with_binary darwin; fi
		;;
	Linux)
		if has apt-get && has dpkg; then
			with_apt
		elif has dnf; then
			with_dnf dnf
		elif has zypper; then
			with_zypper
		elif has yum; then
			with_dnf yum
		elif has apk; then
			with_apk
		else
			with_binary linux
		fi
		;;
	*)
		die "this script is for Linux and macOS; for $(uname -s), see https://github.com/cirope/$PRODUCT-cli#install"
		;;
	esac

	has "$PRODUCT" || die "$PRODUCT was installed but is not on PATH"
	say ""
	say "Installed $("$PRODUCT" --version)."
	say "Upgrade with $upgrade. Next: $PRODUCT login"
}

# Everything runs only once the whole script has arrived.
main "$@"
