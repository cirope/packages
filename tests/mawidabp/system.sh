load_installer
d=$(mktemp -d)
apt-get update -qq >/dev/null && apt-get install -qq -y openssh-server iproute2 >/dev/null

codename=$(supported_codename /etc/os-release)
add_hullop_repository "$codename"
install_docker_packages
command -v docker-credential-ecr-login >/dev/null || fail "ECR helper from the distribution"
apt-cache policy docker-ce | grep -q "$URL/apt $codename" || fail "docker-ce from Hullop"
mkdir -p /tmp/no-apt && printf '#!/bin/sh\nexit 1\n' >/tmp/no-apt/apt-get && chmod +x /tmp/no-apt/apt-get
(
	PATH=/tmp/no-apt:$PATH
	install_docker_packages
) || fail "a rerun leaves installed packages alone (no apt-get)"

write_daemon_json "$d/daemon.json"
assert_eq '{"live-restore": true, "log-driver": "json-file", "log-opts": {"max-size": "50m", "max-file": "5"}}' "$(cat "$d/daemon.json")" daemon.json
echo '{}' >"$d/own.json"
if write_daemon_json "$d/own.json" 2>/dev/null; then fail "an existing daemon.json is kept"; fi
assert_eq '{}' "$(cat "$d/own.json")" "existing daemon.json untouched"

mkdir -p /run/sshd /root/.ssh && /usr/sbin/sshd
printf 'ssh-ed25519 AAAAC3client client@laptop' >/root/.ssh/authorized_keys
ensure_ssh_key "$d"
assert_eq 'ssh-ed25519 AAAAC3client client@laptop' "$(head -n 1 /root/.ssh/authorized_keys)" "the client's last key kept whole"
ensure_ssh_key "$d"
assert_eq 1 "$(grep -c mawidabp-install /root/.ssh/authorized_keys)" "key added once"
assert_mode 700 "$d/ssh"
assert_mode 600 "$d/ssh/id_ed25519"
check_root_ssh "$d/ssh/id_ed25519"
echo "PermitRootLogin no" >/etc/ssh/sshd_config.d/00-no-root.conf
kill "$(cat /run/sshd.pid)" && sleep 1 && /usr/sbin/sshd
assert_fails "root login refused" check_root_ssh "$d/ssh/id_ed25519"

assert_eq h/mw2/c:test-2026.12.11.2 "$(image_ref h mw2/c test 2026.12.11.2)" image_ref
assert_eq h/mw2/c:prod "$(image_ref h mw2/c prod '')" "image_ref, moving tag"
ecr_docker_config 1.dkr.ecr.us-east-1.amazonaws.com "$d/docker"
assert_eq '{"credHelpers": {"1.dkr.ecr.us-east-1.amazonaws.com": "ecr-login"}}' "$(cat "$d/docker/config.json")" credHelpers

echo "a: 1" >"$d/my answers.yml"
assert_eq /etc/mawidabp/answers-input.yml "$(stage_answers "$d/my answers.yml" "$d")" stage_answers
assert_mode 600 "$d/answers-input.yml"
assert_eq "a: 1" "$(cat "$d/answers-input.yml")" "answers copied"
