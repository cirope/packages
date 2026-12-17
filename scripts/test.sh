#!/usr/bin/env bash
# Builds the repositories with a throwaway key from the latest trk release,
# serves them, and installs trk from them with apt (Debian) and dnf
# (Fedora), each verifying the signatures. Then runs trk/install.sh on
# Ubuntu (as a sudoer), Fedora, openSUSE, Alpine and Arch. Needs Docker
# and gh.
#
#   scripts/test.sh
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
net=hullop-packages-test-$$
cleanup() {
	docker rm -f "$net-site" "$net-buzon" "$net-squid" "$net-mitm" >/dev/null 2>&1 || true
	docker network rm "$net" "$net-internal" >/dev/null 2>&1 || true
	docker rmi "$net-tools" >/dev/null 2>&1 || true
	rm -rf "$work"
}
trap cleanup EXIT

mkdir "$work/pkgs"
gh release download --repo cirope/trk-cli --dir "$work/pkgs" \
	--pattern 'trk_linux_*.deb' --pattern 'trk_linux_*.rpm'

docker network create "$net" >/dev/null
url=http://$net-site:8000

echo "== build"
docker run --rm -e DEBIAN_FRONTEND=noninteractive -e OWNER="$(id -u):$(id -g)" -v "$root:/repo:ro" -v "$work:/work" ubuntu:24.04 bash -euc '
	apt-get update -qq >/dev/null
	apt-get install -qq -y apt-utils createrepo-c rpm gpg ca-certificates shellcheck >/dev/null
	export GNUPGHOME=$(mktemp -d)
	gpg --batch --quiet --passphrase "" --quick-gen-key "Hullop test <test@example.com>" rsa4096 sign never
	printf "Package: docker-ce\nPin: version *\nPin-Priority: -1\n" >/etc/apt/preferences.d/no-docker
	useradd -m builder
	su builder -c "/repo/scripts/mirror-docker.sh /tmp/mirror"
	test "$(ls /tmp/mirror/resolute/*.deb | wc -l)" = 6
	test "$(ls /tmp/mirror/trixie/*.deb | wc -l)" = 6
	ls /tmp/mirror/trixie | grep -q "^containerd.io_.*_arm64.deb$"
	gpg --batch --armor --export test@example.com >/tmp/wrong.asc
	if /repo/scripts/mirror-docker.sh /tmp/rejected /tmp/wrong.asc 2>/dev/null; then echo "mirrored with a wrong key"; exit 1; fi
	KEY=test@example.com /repo/scripts/build.sh /work/pkgs /work/site '"$url"' /tmp/mirror
	shellcheck --shell=sh /work/site/mawidabp/install.sh
	# Root in here; hand the site back so the cleanup can remove it.
	chown -R "$OWNER" /work/site
	chmod -R a+rX /work/site
'

docker run -d --name "$net-site" --network "$net" -v "$work/site:/site:ro" \
	python:3-alpine python -m http.server 8000 --directory /site >/dev/null
docker run -d --name "$net-buzon" --network "$net" -v "$root/tests:/tests:ro" \
	python:3-alpine python /tests/buzon-stub.py >/dev/null

echo "== apt (Debian)"
docker run --rm --network "$net" -e DEBIAN_FRONTEND=noninteractive debian:stable-slim bash -euc '
	apt-get update -qq >/dev/null && apt-get install -qq -y curl >/dev/null
	until curl -fsS '"$url"'/hullop.gpg -o /usr/share/keyrings/hullop.gpg; do sleep 1; done
	echo "deb [signed-by=/usr/share/keyrings/hullop.gpg] '"$url"'/apt stable main" >/etc/apt/sources.list.d/hullop.list
	apt-get update -qq >/dev/null
	apt-get install -qq -y trk >/dev/null
	trk --version
'

for image in ubuntu:26.04 debian:13; do
	echo "== apt, Docker and trk ($image)"
	docker run --rm --network "$net" -e DEBIAN_FRONTEND=noninteractive "$image" bash -euc '
		apt-get update -qq >/dev/null && apt-get install -qq -y curl >/dev/null
		curl -fsS '"$url"'/hullop.gpg -o /usr/share/keyrings/hullop.gpg
		. /etc/os-release
		echo "deb [signed-by=/usr/share/keyrings/hullop.gpg] '"$url"'/apt $VERSION_CODENAME main" >/etc/apt/sources.list.d/hullop.list
		apt-get update -qq >/dev/null
		apt-cache policy docker-ce | grep -q "'"$url"'/apt $VERSION_CODENAME"
		apt-get install -qq -y docker-ce docker-ce-cli containerd.io trk >/dev/null
		trk --version
	'
done

run_installer_test() {
	image=$1 test=$2
	shift 2
	echo "== mawidabp: $test ($image)"
	docker run --rm --network "${network:-$net}" -e DEBIAN_FRONTEND=noninteractive -e URL="$url" -e NET="$net" \
		-v "$root/tests:/tests:ro" -v "$root:/repo:ro" "$@" "$image" sh -euc '
		command -v curl >/dev/null || { apt-get update -qq >/dev/null && apt-get install -qq -y curl >/dev/null; }
		. /tests/lib.sh
		. /tests/'"$test"
}
run_installer_test ubuntu:26.04 mawidabp/sites.sh
for image in ubuntu:26.04 debian:13; do
	run_installer_test "$image" mawidabp/checks.sh
	run_installer_test "$image" mawidabp/system.sh
done
run_installer_test debian:13 mawidabp/bundle.sh

echo "== page"
bash "$root/tests/page.sh" "$work/site/mawidabp/index.html" "$net-site:8000" "$root/mawidabp/sites.tsv"

echo "== proxies"
docker network create --internal "$net-internal" >/dev/null
printf 'FROM ubuntu:26.04\nRUN apt-get update -qq && apt-get install -qq -y curl ca-certificates iproute2 >/dev/null\n' |
	docker build -q -t "$net-tools" - >/dev/null
docker run -d --name "$net-squid" --network "$net" ubuntu/squid >/dev/null
docker run -d --name "$net-mitm" --network "$net" mitmproxy/mitmproxy mitmdump --listen-port 8080 >/dev/null
for container in "$net-site" "$net-squid" "$net-mitm"; do
	docker network connect "$net-internal" "$container"
done
until docker cp "$net-mitm:/home/mitmproxy/.mitmproxy/mitmproxy-ca-cert.pem" "$work/mitm-ca.pem" 2>/dev/null; do sleep 1; done
network=$net-internal run_installer_test "$net-tools" mawidabp/proxy.sh -v "$work/mitm-ca.pem:/mitm-ca.pem:ro"
docker exec "$net-squid" grep -q "/apt/dists/resolute" /var/log/squid/access.log

echo "== dnf (Fedora)"
docker run --rm --network "$net" fedora:latest bash -euc '
	curl -fsS '"$url"'/rpm/hullop.repo -o /etc/yum.repos.d/hullop.repo
	dnf install -q -y trk
	rpm -q --qf "%{NAME} %{VERSION} signed: %{RSAHEADER:pgpsig}\n" trk
	trk --version
'

test_install_script() {
	echo "== install.sh ($1)"
	docker run --rm --network "$net" ${PLATFORM:+--platform "$PLATFORM"} "$2" sh -euc "$3"'
		trk --version >/dev/null'
}
test_install_script "Ubuntu, as a sudoer" ubuntu:24.04 '
	apt-get update -qq >/dev/null && apt-get install -qq -y curl sudo >/dev/null
	useradd -m dev && echo "dev ALL=(ALL) NOPASSWD:ALL" >/etc/sudoers.d/dev
	su dev -c "curl -fsSL '"$url"'/trk/install.sh | sh"
	test -f /etc/apt/sources.list.d/hullop.list'
test_install_script Fedora fedora:latest '
	curl -fsSL '"$url"'/trk/install.sh | sh
	test -f /etc/yum.repos.d/hullop.repo'
test_install_script openSUSE opensuse/tumbleweed '
	command -v curl >/dev/null || zypper -q -n install curl >/dev/null
	curl -fsSL '"$url"'/trk/install.sh | sh
	zypper -q repos hullop >/dev/null'
test_install_script "Alpine, with wget" alpine:latest '
	wget -qO- '"$url"'/trk/install.sh | sh
	apk info -e trk >/dev/null'
# Arch publishes amd64 images only.
PLATFORM=linux/amd64 test_install_script "Arch, the binary" archlinux:latest '
	curl -fsSL '"$url"'/trk/install.sh | sh
	test -x /usr/local/bin/trk'
echo "== ok"
