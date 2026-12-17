# Assertions for the installer tests. scripts/test.sh sources this, then a
# test file, inside a container.

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

assert_eq() {
	want=$1 got=$2 what=$3
	[ "$want" = "$got" ] || fail "$what: want [$want], got [$got]"
}

assert_fails() {
	what=$1
	shift
	set +e
	(
		set -e
		"$@"
	) >/dev/null 2>&1
	status=$?
	set -e
	[ "$status" -ne 0 ] || fail "$what: expected a failure"
}

assert_mode() {
	want=$1 file=$2
	got=$(stat -c %a "$file")
	[ "$got" = "$want" ] || fail "$file: mode $got, want $want"
}

load_installer() {
	curl -fsS "$URL/mawidabp/install.sh" -o /tmp/mawidabp-install.sh
	MAWIDABP_INSTALL_AS_LIBRARY=1
	. /tmp/mawidabp-install.sh
}
