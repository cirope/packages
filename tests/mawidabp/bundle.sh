load_installer
channel=test version=''
B=http://$NET-buzon:8001
d=$(mktemp -d)

read_bundle_link "$B/ok?x=1&y=2" "" "$d/bundle.env"
assert_eq "$(curl -fsS "$B/body")" "$(cat "$d/bundle.env")" "stored as received"
assert_mode 600 "$d/bundle.env"
bundle_valid "$d/bundle.env" || fail "a full bundle is valid"
grep -qx 'SMTP_PASSWORD=p@ss w=rd#1' "$d/bundle.env" || fail "keys beyond the required ones kept"

read_bundle_link "$B/pass" pw "$d/p.env"
bundle_valid "$d/p.env" || fail "passphrase sent"
assert_fails "401 with no tty" read_bundle_link "$B/pass" "" "$d/x.env" </dev/null

assert_fails 404 read_bundle_link "$B/gone" "" "$d/x.env"
assert_fails 422 read_bundle_link "$B/bad" "" "$d/x.env"
assert_fails 500 read_bundle_link "$B/fail" "" "$d/x.env"
test ! -e "$d/x.env" || fail "nothing written on 4xx or 5xx"

assert_fails "cut 200" read_bundle_link "$B/cut" "" "$d/c.env"
test ! -e "$d/c.env" || fail "no bundle from a cut 200"
assert_mode 600 "$d/c.env.received"
assert_fails "200 reset mid-body" read_bundle_link "$B/reset" "" "$d/r.env"
test ! -e "$d/r.env" || fail "no bundle from a reset 200"
assert_mode 600 "$d/r.env.received"
assert_fails "200 missing keys" read_bundle_link "$B/invalid" "" "$d/i.env"
assert_eq "APP_LICENSE=x" "$(cat "$d/i.env.received")" "invalid 200 kept as received"

printf 'ab== #c d\n' >"$d/lic"
write_bundle_from_options "$d/lic" 'AKIA:se:cret' 'h.dkr.ecr.us-east-1.amazonaws.com/mw2/install-test' '' "$d/f.env"
assert_eq 'ab== #c d' "$(value_of "$d/f.env" APP_LICENSE)" license
assert_eq AKIA "$(value_of "$d/f.env" REGISTRY_ACCESS_KEY_ID)" "key id"
assert_eq 'se:cret' "$(value_of "$d/f.env" REGISTRY_SECRET_ACCESS_KEY)" secret
assert_eq h.dkr.ecr.us-east-1.amazonaws.com "$(value_of "$d/f.env" REGISTRY_URL)" "registry host"
assert_eq mw2/install-test "$(value_of "$d/f.env" REGISTRY_REPOSITORY)" repository
grep -q '^TLM_DSN=' "$d/f.env" && fail "no TLM_DSN without --tlm-dsn"
assert_mode 600 "$d/f.env"
bundle_valid "$d/f.env" || fail "a fallback bundle is valid"
write_bundle_from_options "$d/lic" AKIA:s h/r 'https://k@tlm.example/1' "$d/t.env"
assert_eq 'https://k@tlm.example/1' "$(value_of "$d/t.env" TLM_DSN)" TLM_DSN
assert_fails "missing --registry" write_bundle_from_options "$d/lic" AKIA:s '' '' "$d/m.env"

before=$(curl -fsS "$B/count")
link="$B/ok"
obtain_bundle "$d/bundle.env"
assert_eq "$before" "$(curl -fsS "$B/count")" "rerun makes no request"
license_file="$d/lic"
assert_fails "link plus fallback" obtain_bundle "$d/new.env"
link='' license_file='' registry_key='' registry=''
assert_fails "neither link nor fallback" obtain_bundle "$d/new.env"
printf ' %s \n' "$B/ok" | script -qec "MAWIDABP_INSTALL_AS_LIBRARY=1 sh -c '. /tmp/mawidabp-install.sh; parse_args; obtain_bundle $d/asked.env'" /dev/null >"$d/tty" ||
	fail "with no link, asks for it on the terminal: $(cat "$d/tty")"
grep -q 'Buzón link: ' "$d/tty" || fail "prompted for the link"
bundle_valid "$d/asked.env" || fail "the pasted link read, spaces trimmed"
