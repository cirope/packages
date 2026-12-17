load_installer
d=$(mktemp -d)
squid=http://$NET-squid:3128
mitm=http://$NET-mitm:8080

parse_args --proxy http://x:1 --no-proxy intra.example
use_proxy "$proxy" "$proxy_bypass"
assert_eq intra.example "$proxy_bypass" "--no-proxy kept as given"
unset http_proxy https_proxy no_proxy HTTP_PROXY HTTPS_PROXY NO_PROXY

save_proxy_env "http://u:p@$NET-squid:3128" intra.example "$d/proxy.env"
assert_eq "NO_PROXY=intra.example" "$(grep ^NO_PROXY "$d/proxy.env")" "NO_PROXY as given"
assert_eq "HTTPS_PROXY=http://u:p@$NET-squid:3128" "$(grep ^HTTPS_PROXY "$d/proxy.env")" HTTPS_PROXY
assert_mode 600 "$d/proxy.env"
proxy='' proxy_bypass=''
load_proxy_env "$d/proxy.env"
assert_eq "http://u:p@$NET-squid:3128" "$proxy" "proxy loaded"
proxy=http://given:1 proxy_bypass=''
load_proxy_env "$d/proxy.env"
assert_eq http://given:1 "$proxy" "options win over proxy.env"

assert_eq "intra.example,localhost,127.0.0.1,::1" "$(host_no_proxy intra.example)" host_no_proxy
assert_eq "localhost,127.0.0.1,::1" "$(host_no_proxy '')" "host_no_proxy, empty"
assert_eq "localhost,127.0.0.1,::1" "$(host_no_proxy localhost)" "host_no_proxy, no duplicates"

configure_apt_proxy "http://u:p@$NET-squid:3128" "$d/apt.conf"
assert_mode 600 "$d/apt.conf"
grep -qxF "Acquire::https::Proxy \"http://u:p@$NET-squid:3128\";" "$d/apt.conf" || fail "apt https proxy"
configure_apt_proxy "$squid" "$d/apt-open.conf"
assert_mode 644 "$d/apt-open.conf"
configure_docker_proxy "http://u:p@$NET-squid:3128" intra.example "$d/docker.conf" "$d/dockerd-proxy.env"
grep -qxF '[Service]' "$d/docker.conf" || fail "drop-in section"
grep -qxF "EnvironmentFile=$d/dockerd-proxy.env" "$d/docker.conf" || fail "drop-in loads the env file"
if grep -q 'u:p@' "$d/docker.conf"; then fail "no credentials in the drop-in, which systemctl show exposes"; fi
assert_mode 600 "$d/dockerd-proxy.env"
grep -qxF "HTTPS_PROXY=http://u:p@$NET-squid:3128" "$d/dockerd-proxy.env" || fail "dockerd HTTPS_PROXY"
grep -qxF 'NO_PROXY=intra.example,localhost,127.0.0.1,::1' "$d/dockerd-proxy.env" || fail "dockerd NO_PROXY"

assert_fails "TLS through mitm without its CA" curl -fsS -x "$mitm" https://download.docker.com/linux/ubuntu/gpg
ca_file=/mitm-ca.pem
(
	use_proxy "$mitm" ""
	fetch_trusting_ca https://download.docker.com/linux/ubuntu/gpg /tmp/gpg
) || fail "the re-run download through sudo trusts --ca-file before trust_ca"
trust_ca /mitm-ca.pem "$d"
curl -fsS -x "$mitm" https://download.docker.com/linux/ubuntu/gpg >/dev/null
grep -qF "$(sed -n 2p /mitm-ca.pem)" "$d/ca-bundle.crt" || fail "ca-bundle has the proxy CA"
[ "$(grep -c 'BEGIN CERTIFICATE' "$d/ca-bundle.crt")" -gt 1 ] || fail "ca-bundle is the full system bundle"

configure_apt_proxy "$squid" /etc/apt/apt.conf.d/90mawidabp-proxy
use_proxy "$squid" ""
add_hullop_repository "$(supported_codename /etc/os-release)"
install_docker_packages
command -v dockerd >/dev/null || fail "Docker installed through the proxy"
