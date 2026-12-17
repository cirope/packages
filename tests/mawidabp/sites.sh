load_installer
grep -q '{packages}' /repo/mawidabp/sites.tsv || fail "packages host is a placeholder"
out=$(print_sites)
for host in secrets.hullop.com api.ecr.us-east-1.amazonaws.com \
	030650017690.dkr.ecr.us-east-1.amazonaws.com \
	prod-us-east-1-starport-layer-bucket.s3.us-east-1.amazonaws.com \
	acme-v02.api.letsencrypt.org registry.ollama.ai security.debian.org \
	dd20bb891979d25aebc8bec07b2b3bbc.r2.cloudflarestorage.com; do
	printf '%s' "$out" | grep -qF "$host" || fail "--sites misses $host"
done
printf 'REGISTRY_URL=1.dkr.ecr.eu-west-1.amazonaws.com\n' >/tmp/b.env
out=$(print_sites /tmp/b.env)
printf '%s' "$out" | grep -qF prod-eu-west-1-starport-layer-bucket.s3.eu-west-1.amazonaws.com || fail "region from bundle"
printf '%s' "$out" | grep -qF api.ecr.eu-west-1.amazonaws.com || fail "api.ecr from bundle"
assert_eq eu-west-1 "$(region_of 1.dkr.ecr.eu-west-1.amazonaws.com)" region_of
assert_fails "unknown channel" parse_args --channel staging
printf 'A=x\nAPP_LICENSE=ab== #c d\n' >/tmp/v.env
assert_eq 'ab== #c d' "$(value_of /tmp/v.env APP_LICENSE)" value_of
LANG=es_AR.UTF-8 print_sites | grep -q 'Sitios' || fail "Spanish headings with LANG=es"
