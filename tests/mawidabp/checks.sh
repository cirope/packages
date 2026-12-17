load_installer
assert_eq "$(. /etc/os-release; echo "$VERSION_CODENAME")" "$(supported_codename /etc/os-release)" codename
printf 'ID=debian\nVERSION_ID="12"\nVERSION_CODENAME=bookworm\n' >/tmp/os
assert_fails "Debian 12 refused" supported_codename /tmp/os
check_resources 4 8 40 no
check_resources 3 6 30 no 2>/dev/null
assert_fails "3 GB RAM refused" check_resources 4 3 40 no
check_resources 1 1 5 yes 2>/dev/null
apt-get install -qq -y python3 iproute2 >/dev/null
check_ports_free
python3 -m http.server 80 >/dev/null 2>&1 &
sleep 1
assert_fails "port 80 taken" check_ports_free
kill $!
check_no_foreign_docker
echo "deb https://download.docker.com/linux/debian trixie stable" >/etc/apt/sources.list.d/docker.list
assert_fails "Docker's own repository" check_no_foreign_docker
rm /etc/apt/sources.list.d/docker.list
apt-get install -qq -y docker.io >/dev/null 2>&1
assert_fails "docker.io" check_no_foreign_docker
