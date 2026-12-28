#!/usr/bin/env bash
# Builds small local packages with the real makepkg. The AUR, sudo and pacman
# are stand-ins that only touch a temporary directory, so nothing is installed.
# Needs Arch with base-devel, git and jq, and a user that is not root.
set -Eeuo pipefail

ROOT=$(cd -- "$(dirname -- "$(readlink -f -- "$0")")/.." && pwd)
TMP_ROOT=$(mktemp -d)
trap 'rm -rf -- "$TMP_ROOT"' EXIT

fake_bin="${TMP_ROOT}/bin"
export FAKE_DB="${TMP_ROOT}/pacdb"
export FAKE_RPC="${TMP_ROOT}/rpc"
mkdir -p "$fake_bin" "$FAKE_DB" "$FAKE_RPC" "${TMP_ROOT}/git" "${TMP_ROOT}/home"

export HOME="${TMP_ROOT}/home"
export SLEEP_AUR_STATE_DIR="${TMP_ROOT}/state"
export SLEEP_AUR_BUILD_DIR="${TMP_ROOT}/build"
export SLEEP_AUR_RUNTIME_DIR="${TMP_ROOT}/run"
export SLEEP_AUR_CONFIG_FILE="${TMP_ROOT}/config"
export SLEEP_AUR_LEGACY_DIR="${TMP_ROOT}/legacy"
export UPDATE_CHECK=0
export AUR_GIT_URL="${TMP_ROOT}/git"
export MAKEPKG_CONF="${TMP_ROOT}/makepkg.conf"
export SUDO_CMD="${fake_bin}/sudo"

cat > "$MAKEPKG_CONF" <<'EOF'
source /etc/makepkg.conf
unset PKGDEST SRCDEST SRCPKGDEST LOGDEST BUILDDIR
CARCH="x86_64"
OPTIONS=(!strip !debug !lto)
EOF

cat > "${fake_bin}/sudo" <<'EOF'
#!/usr/bin/env bash
[[ $1 == -v ]] && exit 0
exec "$@"
EOF

# One file per installed name in FAKE_DB: "<version>".
cat > "${fake_bin}/pacman" <<'EOF'
#!/usr/bin/env bash
operation=$1
shift
args=()
for arg in "$@"; do
    [[ $arg == -* ]] || args+=("$arg")
done
case "$operation" in
    -Q)
        [[ -r $FAKE_DB/${args[0]} ]] || exit 1
        printf '%s %s\n' "${args[0]}" "$(<"$FAKE_DB/${args[0]}")"
        ;;
    -T)
        missing=0
        for dep in "${args[@]}"; do
            name=${dep%%[<>=]*}
            [[ -r $FAKE_DB/$name ]] && continue
            printf '%s\n' "$dep"
            missing=1
        done
        (( missing == 0 )) || exit 127
        ;;
    -Qi) printf 'Depends On      : None\n' ;;
    -Qp) exec /usr/bin/pacman -Qp -- "${args[@]}" ;;
    -U)
        for file in "${args[@]}"; do
            info=$(bsdtar -xOf "$file" .PKGINFO)
            version=$(sed -n 's/^pkgver = //p' <<<"$info")
            name=$(sed -n 's/^pkgname = //p' <<<"$info")
            printf '%s' "$version" > "$FAKE_DB/$name"
            while IFS= read -r provided; do
                [[ -z $provided ]] || printf '%s' "$version" > "$FAKE_DB/$provided"
            done < <(sed -n 's/^provides = //p' <<<"$info")
        done
        ;;
    *) exit 1 ;;
esac
EOF

cat > "${fake_bin}/curl" <<'EOF'
#!/usr/bin/env bash
names=()
url=""
for arg in "$@"; do
    case "$arg" in
        arg=*|'arg[]='*) names+=("${arg#*=}") ;;
        http*) url=$arg ;;
    esac
done
files=()
for name in "${names[@]}"; do
    if [[ $url == *by=provides* ]]; then
        [[ -r $FAKE_RPC/provides.$name ]] || continue
        name=$(<"$FAKE_RPC/provides.$name")
    fi
    [[ -r $FAKE_RPC/$name.json ]] && files+=("$FAKE_RPC/$name.json")
done
if ((${#files[@]} == 0)); then
    printf '{"resultcount":0,"results":[]}\n'
else
    jq -s '{resultcount: length, results: .}' "${files[@]}"
fi
EOF
chmod +x "${fake_bin}"/*
export PATH="${fake_bin}:${PATH}"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    printf '%s\n' "${output:-}" >&2
    exit 1
}

assert_installed() {
    [[ -r $FAKE_DB/$1 && $(<"$FAKE_DB/$1") == "$2" ]] || fail "$1 $2 is not installed"
}

# publish <pkgbase> <version> <pkgname list> <extra PKGBUILD lines>
publish() {
    local base=$1
    local version=$2
    local names=$3
    local extra=${4:-}
    local repo="${TMP_ROOT}/git/${base}.git"
    local name=""

    [[ -d $repo ]] || git init -q "$repo"
    {
        printf 'pkgbase=%s\npkgname=(%s)\npkgver=%s\npkgrel=1\n' "$base" "$names" "$version"
        printf "arch=('x86_64' 'aarch64')\n%s\n" "$extra"
        for name in $names; do
            printf 'package_%s() { install -d "$pkgdir/usr/share/%s"; }\n' "$name" "$name"
            jq -n --arg name "$name" --arg base "$base" --arg version "${version}-1" \
                '{Name: $name, PackageBase: $base, Version: $version, NumVotes: 1}' \
                > "${FAKE_RPC}/${name}.json"
        done
    } > "${repo}/PKGBUILD"
    git -C "$repo" add -A
    git -C "$repo" -c user.name=test -c user.email=test@localhost commit -qm "$version"
}

sleep_aur() {
    "${ROOT}/src/sleep-aur" "$@" 2>&1
}

printf '==> Dependency from the AUR, other architectures ignored\n'
publish libdemo 1 libdemo
publish app 1 app "depends=('libdemo')
depends_aarch64=('missing-on-this-machine')"
output=$(sleep_aur install -y app) || fail "install app"
assert_installed app 1-1
assert_installed libdemo 1-1
[[ $(jq -r .reason "${SLEEP_AUR_STATE_DIR}/db/libdemo.json") == dependency ]] || fail "libdemo reason"
[[ -r ${SLEEP_AUR_STATE_DIR}/reviewed/app/PKGBUILD ]] || fail "no copy of the built files"

printf '==> Dependency that only exists as provides\n'
publish provider 1 provider "provides=('virtual-demo')"
printf 'provider' > "${FAKE_RPC}/provides.virtual-demo"
publish consumer 1 consumer "depends=('virtual-demo')"
if output=$(sleep_aur install -y consumer); then
    fail "-y picked a provider"
fi
[[ $output == *"only provided by these AUR packages: provider"* ]] || fail "provider message"
output=$(sleep_aur install -y provider) || fail "install provider"
output=$(sleep_aur install -y consumer) || fail "install consumer"
assert_installed consumer 1-1

printf '==> Update: split packages built once, a failure does not stop the rest\n'
publish split 1 "split-a split-b"
publish broken 1 broken
output=$(sleep_aur install -y split-a) || fail "install split"
output=$(sleep_aur install -y broken) || fail "install broken"
publish broken 2 broken "build() { false; }"
publish split 2 "split-a split-b"
if output=$(sleep_aur update --all -y); then
    fail "update with a broken package succeeded"
fi
assert_installed split-a 2-1
assert_installed split-b 2-1
assert_installed broken 1-1
[[ $output == *"Not updated: broken"* ]] || fail "failure summary"
[[ $(grep -c 'Downloading split from the AUR' <<<"$output") == 1 ]] || fail "split built more than once"
[[ $(jq -r .reason "${SLEEP_AUR_STATE_DIR}/db/libdemo.json") == dependency ]] || fail "reason changed"

printf '\nAll build tests passed.\n'
