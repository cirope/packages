#!/bin/sh
# Installs Mawida BP on an Ubuntu 26.04 or Debian 13 server (amd64, arm64):
#
#   curl -fsSL @URL@/mawidabp/install.sh | sh [-s -- options]
#
# It checks the server, installs Docker from Hullop's repository, asks for
# the Buzón link and saves the client's bundle from it (read once) in
# /etc/mawidabp, pulls the client's Mawida BP image and runs its installer,
# bin/install. Running it again skips what is done and opens bin/install
# again. --help lists the options.
set -eu

URL=@URL@
DEFAULT_REGISTRY=@DEFAULT_REGISTRY@
ETC=/etc/mawidabp
LOG=/var/log/mawidabp
buzon_timeout=120

say() { printf '%s\n' "$*" >&2; }
die() {
	say "mawidabp install: $*"
	exit 1
}
has() { command -v "$1" >/dev/null 2>&1; }

fetch() {
	from=$1 to=$2
	curl -fsSL --proto-redir '=https' -o "$to" "$from"
}

fetch_trusting_ca() {
	from=$1 to=$2
	if [ -n "$ca_file" ]; then
		curl -fsSL --proto-redir '=https' --cacert "$ca_file" -o "$to" "$from"
	else
		fetch "$from" "$to"
	fi
}

write_file() {
	mode=$1 dest=$2
	mkdir -p "$(dirname "$dest")"
	written=$(mktemp "$dest.XXXXXX")
	cat >"$written"
	chmod "$mode" "$written"
	mv "$written" "$dest"
}

usage() {
	cat <<'USAGE'
usage: install.sh [<buzón link>] [options]

With no link and no --license-file, it asks for the link on the terminal,
which keeps it out of the process list. Pass it only for unattended runs.

  --channel prod|test         image channel to pull (default prod)
  --version X                 pull the fixed <channel>-X tag
  --answers FILE              answers file for bin/install
  --passphrase P              the Buzón link's passphrase
  --license-file FILE         with no link: the license
  --registry-key ID:SECRET    with no link: the registry pull key
  --registry HOST/REPOSITORY  with no link: where to pull from
  --tlm-dsn DSN               with no link, optional: Tlm's DSN
  --proxy URL                 outbound HTTP(S) proxy, http://[user:pass@]host:port
  --no-proxy LIST             hosts reached without the proxy
  --ca-file FILE              the proxy's CA, for a TLS-inspecting proxy
  --sites                     print the sites this server reaches, and exit
USAGE
}

parse_args() {
	link='' channel=prod version='' answers='' passphrase='' license_file=''
	registry_key='' registry='' tlm_dsn='' proxy='' proxy_bypass='' ca_file='' sites_only=''
	while [ $# -gt 0 ]; do
		case $1 in
		--*=*)
			option=${1%%=*} value=${1#*=}
			shift
			set -- "$option" "$value" "$@"
			continue
			;;
		--sites) sites_only=1 ;;
		--help | -h)
			usage
			exit 0
			;;
		--channel | --version | --answers | --passphrase | --license-file | --registry-key | \
			--registry | --tlm-dsn | --proxy | --no-proxy | --ca-file)
			[ $# -ge 2 ] || die "$1 needs a value"
			set_option "$1" "$2"
			shift
			;;
		-*) die "unknown option $1" ;;
		*)
			[ -z "$link" ] || die "one Buzón link only"
			link=$1
			;;
		esac
		shift
	done
	case $channel in
	prod | test) ;;
	*) die "--channel is prod or test, not $channel" ;;
	esac
}

set_option() {
	option=$1 value=$2
	case $option in
	--channel) channel=$value ;;
	--version) version=$value ;;
	--answers) answers=$value ;;
	--passphrase) passphrase=$value ;;
	--license-file) license_file=$value ;;
	--registry-key) registry_key=$value ;;
	--registry) registry=$value ;;
	--tlm-dsn) tlm_dsn=$value ;;
	--proxy) proxy=$value ;;
	--no-proxy) proxy_bypass=$value ;;
	--ca-file) ca_file=$value ;;
	esac
}

user_agent() {
	echo "mawidabp-install/$channel${version:+-$version}"
}

value_of() {
	file=$1 key=$2
	sed -n "s/^$key=//p" "$file" | head -n 1
}

region_of() {
	case $1 in
	*.dkr.ecr.*.amazonaws.com)
		region=${1#*.dkr.ecr.}
		echo "${region%.amazonaws.com}"
		;;
	*) return 1 ;;
	esac
}

supported_codename() {
	os_release=$1
	id=$(sed -n 's/^ID=//p' "$os_release" | tr -d '"')
	version_id=$(sed -n 's/^VERSION_ID=//p' "$os_release" | tr -d '"')
	case $id:$version_id in
	ubuntu:26.04) echo resolute ;;
	debian:13) echo trixie ;;
	*) die "Mawida BP needs Ubuntu 26.04 or Debian 13, not $id $version_id" ;;
	esac
}

arch() {
	case $(uname -m) in
	x86_64 | amd64) echo amd64 ;;
	aarch64 | arm64) echo arm64 ;;
	*) die "Mawida BP needs amd64 or arm64, not $(uname -m)" ;;
	esac
}

check_minimum() {
	what=$1 have=$2 want=$3 rerun=$4
	[ "$have" -lt "$want" ] || return 0
	if [ "$rerun" = no ] && [ "$have" -lt $((want / 2)) ]; then
		die "this server has $have $what; Mawida BP needs $want, and at least $((want / 2)) to try"
	fi
	say "warning: this server has $have $what; Mawida BP needs $want"
}

check_resources() {
	cpus=$1 ram_gb=$2 var_free_gb=$3 rerun=$4
	check_minimum CPUs "$cpus" 4 "$rerun"
	check_minimum "GB of RAM" "$ram_gb" 8 "$rerun"
	check_minimum "GB free in /var" "$var_free_gb" 40 "$rerun"
}

ram_gb() {
	awk '/^MemTotal:/ { printf "%d\n", ($2 + 524288) / 1048576 }' /proc/meminfo
}

var_free_gb() {
	df -BG --output=avail /var | tail -n 1 | tr -dc 0-9
}

check_ports_free() {
	has ss || die "needs ss (iproute2) to check ports 80 and 443"
	for port in 80 443; do
		if ss -ltnH "sport = :$port" | grep -q .; then
			die "port $port is in use; Mawida BP serves on 80 and 443"
		fi
	done
}

installed() {
	dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'ok installed'
}

check_no_foreign_docker() {
	for package in docker.io podman-docker; do
		if installed "$package"; then
			die "$package is installed; Mawida BP installs Docker from Hullop's repository. Remove it first: apt-get purge $package"
		fi
	done
	if has snap && snap list docker >/dev/null 2>&1; then
		die "Docker's snap is installed; Mawida BP installs Docker from Hullop's repository. Remove it first: snap remove docker"
	fi
	if grep -rqs download.docker.com /etc/apt/sources.list /etc/apt/sources.list.d; then
		die "Docker's own apt repository is configured; remove it from /etc/apt, so the server reaches only the published sites"
	fi
}

check_server() {
	rerun=$1
	has curl || die "needs curl"
	codename=$(supported_codename /etc/os-release)
	arch >/dev/null
	check_resources "$(nproc)" "$(ram_gb)" "$(var_free_gb)" "$rerun"
	[ "$rerun" = yes ] || check_ports_free
	check_no_foreign_docker
}

bundle_valid() {
	file=$1
	for key in APP_LICENSE REGISTRY_URL REGISTRY_REPOSITORY REGISTRY_ACCESS_KEY_ID REGISTRY_SECRET_ACCESS_KEY; do
		grep -q "^$key=." "$file" || return 1
	done
}

has_tty() { (: </dev/tty) 2>/dev/null; }

ask_link() {
	printf 'Buzón link: ' >/dev/tty
	read -r answer </dev/tty || answer=''
	printf '%s' "$answer"
}

ask_passphrase() {
	printf 'Passphrase for the Buzón link: ' >/dev/tty
	stty -echo </dev/tty 2>/dev/null || true
	IFS= read -r answer </dev/tty || answer=''
	stty echo </dev/tty 2>/dev/null || true
	printf '\n' >/dev/tty
	printf '%s' "$answer"
}

request_bundle() {
	from=$1 phrase=$2 to=$3
	headers=$(mktemp)
	printf 'Accept: text/plain\n' >"$headers"
	[ -z "$phrase" ] || printf 'X-Passphrase: %s\n' "$phrase" >>"$headers"
	curl -sS --max-time "$buzon_timeout" -o "$to" -w '%{http_code}' -H "@$headers" -A "$(user_agent)" "$from" &&
		status=0 || status=$?
	rm -f "$headers"
	return "$status"
}

keep_spent_answer() {
	received=$1 dest=$2 why=$3
	mv "$received" "$dest.received"
	die "the Buzón link is spent, but its answer $why. It is kept in $dest.received. Ask for a new link, or use --license-file, --registry-key and --registry."
}

read_bundle_link() {
	from=$1 phrase=$2 dest=$3
	received=$(mktemp "$dest.XXXXXX")
	code=$(request_bundle "$from" "$phrase" "$received") && curl_status=0 || curl_status=$?
	if [ "$curl_status" != 0 ] && [ "$code" = 200 ]; then
		keep_spent_answer "$received" "$dest" "was cut off (curl exit $curl_status)"
	elif [ "$curl_status" != 0 ]; then
		rm -f "$received"
		die "could not reach the Buzón (curl exit $curl_status). Run the command again; if the link was spent, ask for a new one."
	fi
	case $code in
	200)
		bundle_valid "$received" || keep_spent_answer "$received" "$dest" "lacks required keys"
		mv "$received" "$dest"
		;;
	401)
		if [ -z "$phrase" ] && has_tty; then
			rm -f "$received"
			read_bundle_link "$from" "$(ask_passphrase)" "$dest"
			return
		fi
		refused "$received" "$code" "Pass the link's passphrase with --passphrase."
		;;
	4??) refused "$received" "$code" "" ;;
	*)
		rm -f "$received"
		die "the Buzón answered $code. Run the command again; if the link was spent, ask for a new one."
		;;
	esac
}

refused() {
	received=$1 code=$2 hint=$3
	reason=$(cat "$received")
	rm -f "$received"
	die "the Buzón refused the link ($code): $reason${hint:+ $hint}"
}

license_line() {
	text=$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$1" | sed '/^$/d')
	case $text in
	*"
"*) die "the license file must hold a single line" ;;
	esac
	printf '%s' "$text"
}

write_bundle_from_options() {
	license_path=$1 key=$2 where=$3 dsn=$4 dest=$5
	if [ -z "$license_path" ] || [ -z "$key" ] || [ -z "$where" ]; then
		die "with no Buzón link, give all of --license-file, --registry-key and --registry"
	fi
	[ -r "$license_path" ] || die "cannot read the license file $license_path"
	case $key in *:*) ;; *) die "--registry-key is ID:SECRET" ;; esac
	case $where in */*) ;; *) die "--registry is HOST/REPOSITORY" ;; esac
	license=$(license_line "$license_path")
	{
		printf 'APP_LICENSE=%s\n' "$license"
		printf 'REGISTRY_URL=%s\nREGISTRY_REPOSITORY=%s\n' "${where%%/*}" "${where#*/}"
		printf 'REGISTRY_ACCESS_KEY_ID=%s\nREGISTRY_SECRET_ACCESS_KEY=%s\n' "${key%%:*}" "${key#*:}"
		[ -z "$dsn" ] || printf 'TLM_DSN=%s\n' "$dsn"
	} | write_file 600 "$dest"
}

obtain_bundle() {
	dest=$1
	[ ! -e "$dest" ] || return 0
	fallback=$license_file$registry_key$registry$tlm_dsn
	if [ -z "$link$fallback" ] && has_tty; then
		link=$(ask_link)
	fi
	if [ -n "$link" ] && [ -n "$fallback" ]; then
		die "give either a Buzón link or --license-file, --registry-key and --registry, not both"
	elif [ -n "$link" ]; then
		read_bundle_link "$link" "$passphrase" "$dest"
	elif [ -n "$fallback" ]; then
		write_bundle_from_options "$license_file" "$registry_key" "$registry" "$tlm_dsn" "$dest"
	else
		die "needs a Buzón link, or --license-file, --registry-key and --registry"
	fi
}

save_proxy_env() {
	address=$1 list=$2 dest=$3
	printf 'HTTP_PROXY=%s\nHTTPS_PROXY=%s\nNO_PROXY=%s\n' "$address" "$address" "$list" |
		write_file 600 "$dest"
}

load_proxy_env() {
	file=$1
	[ -z "$proxy$proxy_bypass" ] && [ -r "$file" ] || return 0
	proxy=$(value_of "$file" HTTPS_PROXY)
	proxy_bypass=$(value_of "$file" NO_PROXY)
}

host_no_proxy() {
	list=$1
	for name in localhost 127.0.0.1 ::1; do
		case ,$list, in
		*,"$name",*) ;;
		*) list=${list:+$list,}$name ;;
		esac
	done
	echo "$list"
}

use_proxy() {
	address=$1 list=$(host_no_proxy "$2")
	export http_proxy="$address" https_proxy="$address" no_proxy="$list"
	export HTTP_PROXY="$address" HTTPS_PROXY="$address" NO_PROXY="$list"
}

mode_for_proxy() {
	case $1 in
	*@*) echo 600 ;;
	*) echo 644 ;;
	esac
}

configure_apt_proxy() {
	address=$1 file=$2
	printf 'Acquire::http::Proxy "%s";\nAcquire::https::Proxy "%s";\n' "$address" "$address" |
		write_file "$(mode_for_proxy "$address")" "$file"
}

configure_docker_proxy() {
	address=$1 list=$2 drop_in=$3 env_file=$4
	printf 'HTTP_PROXY=%s\nHTTPS_PROXY=%s\nNO_PROXY=%s\n' "$address" "$address" "$(host_no_proxy "$list")" |
		write_file 600 "$env_file"
	printf '[Service]\nEnvironmentFile=%s\n' "$env_file" | write_file 644 "$drop_in"
}

trust_ca() {
	ca=$1 home=$2
	has update-ca-certificates || die "needs update-ca-certificates (the ca-certificates package) for --ca-file"
	install -m 0644 "$ca" /usr/local/share/ca-certificates/mawidabp-proxy.crt
	update-ca-certificates >/dev/null
	install -m 0644 /etc/ssl/certs/ca-certificates.crt "$home/ca-bundle.crt"
}

add_hullop_repository() {
	codename=$1
	keyring=$(mktemp)
	fetch "$URL/hullop.gpg" "$keyring"
	write_file 644 /usr/share/keyrings/hullop.gpg <"$keyring"
	rm -f "$keyring"
	echo "deb [signed-by=/usr/share/keyrings/hullop.gpg] $URL/apt $codename main" |
		write_file 644 /etc/apt/sources.list.d/hullop.list
	apt-get update -qq
}

install_docker_packages() {
	set --
	for package in docker-ce docker-ce-cli containerd.io amazon-ecr-credential-helper; do
		installed "$package" || set -- "$@" "$package"
	done
	[ $# -eq 0 ] || DEBIAN_FRONTEND=noninteractive apt-get install -qq -y --no-install-recommends "$@" >/dev/null
}

write_daemon_json() {
	file=$1
	if [ -e "$file" ]; then
		say "note: keeping $file as it is; Mawida BP recommends live-restore and log rotation in it"
		return 1
	fi
	echo '{"live-restore": true, "log-driver": "json-file", "log-opts": {"max-size": "50m", "max-file": "5"}}' |
		write_file 644 "$file"
}

restart_docker() {
	systemctl daemon-reload
	systemctl restart docker
}

ensure_ssh_key() {
	home=$1
	key=$home/ssh/id_ed25519
	has ssh-keygen || die "needs ssh-keygen (openssh-client)"
	install -d -m 0700 "$home/ssh"
	[ -e "$key" ] || ssh-keygen -q -t ed25519 -N '' -C mawidabp-install -f "$key"
	chmod 600 "$key"
	install -d -m 0700 /root/.ssh
	touch /root/.ssh/authorized_keys
	chmod 600 /root/.ssh/authorized_keys
	public_key=$(cat "$key.pub")
	grep -qxF "$public_key" /root/.ssh/authorized_keys && return 0
	[ -z "$(tail -c 1 /root/.ssh/authorized_keys)" ] || echo >>/root/.ssh/authorized_keys
	echo "$public_key" >>/root/.ssh/authorized_keys
}

check_root_ssh() {
	key=$1
	ssh -i "$key" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/dev/null \
		-o LogLevel=ERROR root@127.0.0.1 true 2>/dev/null ||
		die "Mawida BP's installer logs in to this server as root over SSH at 127.0.0.1 with $key, and that failed. Check that sshd is running and allows root key logins (PermitRootLogin prohibit-password, the default)."
}

image_ref() {
	registry_url=$1 repository=$2 image_channel=$3 image_version=$4
	echo "$registry_url/$repository:$image_channel${image_version:+-$image_version}"
}

ecr_docker_config() {
	host=$1 dir=$2
	printf '{"credHelpers": {"%s": "ecr-login"}}\n' "$host" | write_file 600 "$dir/config.json"
}

pull_image() {
	bundle=$1 image=$2
	config=$(mktemp -d)
	ecr_docker_config "$(value_of "$bundle" REGISTRY_URL)" "$config"
	DOCKER_CONFIG=$config AWS_ACCESS_KEY_ID=$(value_of "$bundle" REGISTRY_ACCESS_KEY_ID) \
		AWS_SECRET_ACCESS_KEY=$(value_of "$bundle" REGISTRY_SECRET_ACCESS_KEY) \
		docker pull --quiet "$image" >/dev/null && status=0 || status=$?
	rm -rf "$config"
	[ "$status" = 0 ] || die "could not pull $image; check the registry key and the channel (--channel prod|test)"
}

stage_answers() {
	file=$1 home=$2
	[ -r "$file" ] || die "cannot read the answers file $file"
	if [ "$(readlink -f "$file")" != "$(readlink -f "$home/answers-input.yml")" ]; then
		write_file 600 "$home/answers-input.yml" <"$file"
	fi
	echo "$ETC/answers-input.yml"
}

run_wizard() {
	image=$1 answers_path=$2
	set -- --rm --user 0:0 --network host \
		-v "$ETC:$ETC" -v "$LOG:$LOG" -v /var/run/docker.sock:/var/run/docker.sock \
		-e MAWIDABP_HOME="$ETC" -e MAWIDABP_LOG="$LOG"
	[ -z "$proxy" ] || set -- "$@" -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY
	[ ! -e "$ETC/ca-bundle.crt" ] || set -- "$@" -e SSL_CERT_FILE="$ETC/ca-bundle.crt"
	set -- "$@" "$image" bin/install
	[ -z "$answers_path" ] || set -- "$@" --answers "$answers_path"
	if has_tty; then
		docker run -it "$@" </dev/tty
	else
		docker run -i "$@" </dev/null
	fi
}

become_root() {
	[ "$(id -u)" != 0 ] || return 0
	if has sudo; then
		elevate=sudo
	elif has doas; then
		elevate=doas
	else
		die "run this as root, or install sudo"
	fi
	self=$(mktemp)
	fetch_trusting_ca "$URL/mawidabp/install.sh" "$self"
	exec "$elevate" sh "$self" "$@"
}

print_sites() {
	bundle=${1:-}
	registry_host=$DEFAULT_REGISTRY
	if [ -n "$bundle" ] && [ -r "$bundle" ]; then
		registry_host=$(value_of "$bundle" REGISTRY_URL)
	fi
	region=$(region_of "$registry_host") || region="<region>"
	packages_host=${URL#*://}
	case ${LANG:-} in
	es*) language=es ;;
	*) language=en ;;
	esac
	sites_tsv | awk -F '\t' -v language="$language" -v registry="$registry_host" \
		-v region="$region" -v packages="${packages_host%%/*}" '
		BEGIN {
			title["es", "install"] = "Sitios para instalar y actualizar"
			title["en", "install"] = "Sites to install and update"
			title["es", "inbound"] = "Entrada, según el certificado elegido"
			title["en", "inbound"] = "Inbound, by the certificate chosen"
			title["es", "app"] = "Sitios de la aplicación, todos configurados por el cliente"
			title["en", "app"] = "Application sites, all configured by the client"
			title["es", "model"] = "Modelo de búsqueda, solo en la fase 1"
			title["en", "model"] = "Search model, phase 1 only"
		}
		function fill(text) {
			gsub(/\{registry\}/, registry, text)
			gsub(/\{region\}/, region, text)
			gsub(/\{packages\}/, packages, text)
			return text
		}
		$1 != group {
			group = $1
			printf "%s%s\n", (NR > 1 ? "\n" : ""), title[language, group]
		}
		{ printf "  %s\n      %s\n", fill($2), fill(language == "es" ? $3 : $4) }
	'
}

sites_tsv() {
	cat <<'SITES'
@SITES_TSV@
SITES
}

main() {
	parse_args "$@"
	if [ -n "$sites_only" ]; then
		print_sites "$ETC/bundle.env"
		exit 0
	fi
	[ -z "$proxy" ] || use_proxy "$proxy" "$proxy_bypass"
	become_root "$@"

	rerun=no
	[ ! -e "$ETC/bundle.env" ] || rerun=yes
	say "Checking this server..."
	check_server "$rerun"
	install -d -m 0700 "$ETC"

	restart=no
	load_proxy_env "$ETC/proxy.env"
	if [ -n "$proxy" ]; then
		say "Using the proxy $proxy..."
		save_proxy_env "$proxy" "$proxy_bypass" "$ETC/proxy.env"
		use_proxy "$proxy" "$proxy_bypass"
		configure_apt_proxy "$proxy" /etc/apt/apt.conf.d/90mawidabp-proxy
		dockerd_env=$ETC/dockerd-proxy.env
		before=$(cat "$dockerd_env" 2>/dev/null || true)
		configure_docker_proxy "$proxy" "$proxy_bypass" \
			/etc/systemd/system/docker.service.d/mawidabp-proxy.conf "$dockerd_env"
		[ "$before" = "$(cat "$dockerd_env")" ] || restart=yes
	fi
	[ -z "$ca_file" ] || trust_ca "$ca_file" "$ETC"

	say "Installing Docker from Hullop's repository..."
	add_hullop_repository "$codename"
	install_docker_packages
	if write_daemon_json /etc/docker/daemon.json; then restart=yes; fi
	[ "$restart" = no ] || restart_docker

	say "Preparing SSH for Mawida BP's installer..."
	ensure_ssh_key "$ETC"
	check_root_ssh "$ETC/ssh/id_ed25519"

	obtain_bundle "$ETC/bundle.env"
	image=$(image_ref "$(value_of "$ETC/bundle.env" REGISTRY_URL)" \
		"$(value_of "$ETC/bundle.env" REGISTRY_REPOSITORY)" "$channel" "$version")
	say "Pulling $image..."
	pull_image "$ETC/bundle.env" "$image"

	answers_path=''
	[ -z "$answers" ] || answers_path=$(stage_answers "$answers" "$ETC")
	install -d -m 0755 "$LOG"
	run_wizard "$image" "$answers_path"
}

# Everything runs only once the whole script has arrived.
[ "${MAWIDABP_INSTALL_AS_LIBRARY:-}" = 1 ] || main "$@"
