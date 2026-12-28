#!/usr/bin/env bash
set -Eeuo pipefail

ROOT=$(cd -- "$(dirname -- "$(readlink -f -- "$0")")/.." && pwd)
TMP_ROOT=$(mktemp -d)
trap 'rm -rf -- "$TMP_ROOT"' EXIT

export SLEEP_AUR_STATE_DIR="${TMP_ROOT}/state"
export SLEEP_AUR_BUILD_DIR="${TMP_ROOT}/build"
export SLEEP_AUR_CONFIG_FILE="${TMP_ROOT}/config"
export SLEEP_AUR_LEGACY_DIR="${TMP_ROOT}/legacy"
export UPDATE_CHECK=0

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

assert_contains() {
    local haystack=$1
    local needle=$2
    local label=${3:-output}

    [[ $haystack == *"$needle"* ]] || fail "${label} does not contain: ${needle}"
}

printf '==> Validating syntax\n'
for file in "${ROOT}/installer.sh" "${ROOT}/src/sleep-aur" "${ROOT}"/src/lib/*.sh; do
    bash -n "$file"
done

printf '==> Version\n'
output=$("${ROOT}/src/sleep-aur" --version)
assert_contains "$output" "sleep-aur" "version"

printf '==> Help\n'
output=$("${ROOT}/src/sleep-aur" --help)
assert_contains "$output" "install <package...>" "help"

printf '==> Empty list\n'
output=$("${ROOT}/src/sleep-aur" list 2>&1)
assert_contains "$output" "No packages managed" "list"

printf '==> Empty logs\n'
output=$("${ROOT}/src/sleep-aur" logs 2>&1)
assert_contains "$output" "No logs found" "logs"

printf '==> Update check\n'
fake_bin="${TMP_ROOT}/fakebin"
mkdir -p "$fake_bin"
cat > "${fake_bin}/curl" <<'EOF'
#!/usr/bin/env bash
printf 'https://github.com/the-sleepless/sleep-aur/releases/tag/v9.9.9'
EOF
chmod +x "${fake_bin}/curl"
output=$(PATH="${fake_bin}:${PATH}" UPDATE_CHECK=1 UPDATE_CHECK_INTERVAL=0 \
    SLEEP_AUR_STATE_DIR="${TMP_ROOT}/update-state" \
    "${ROOT}/src/sleep-aur" list 2>&1)
assert_contains "$output" "A new version of sleep-aur is available: 9.9.9" "update-check"
output=$(PATH="${fake_bin}:${PATH}" UPDATE_CHECK=1 UPDATE_CHECK_INTERVAL=7200 \
    SLEEP_AUR_STATE_DIR="${TMP_ROOT}/update-state" \
    "${ROOT}/src/sleep-aur" list 2>&1)
[[ $output != *"A new version of sleep-aur"* ]] || fail "update notice repeated"

printf '==> Installed by a package\n'
printf '#!/usr/bin/env bash\necho zzzyra-system\n' > "${fake_bin}/pacman"
chmod +x "${fake_bin}/pacman"
output=$(PATH="${fake_bin}:${PATH}" UPDATE_CHECK=1 UPDATE_CHECK_INTERVAL=0 \
    SLEEP_AUR_STATE_DIR="${TMP_ROOT}/packaged-state" \
    "${ROOT}/src/sleep-aur" list 2>&1)
[[ $output != *"A new version of sleep-aur"* ]] || fail "packaged copy offered an update"
if output=$(PATH="${fake_bin}:${PATH}" "${ROOT}/src/sleep-aur" self update 2>&1); then
    fail "packaged copy updated itself"
fi
assert_contains "$output" "part of the zzzyra-system package" "packaged self update"
rm -f "${fake_bin}/pacman"

printf '==> Manifest\n'
mkdir -p "${SLEEP_AUR_STATE_DIR}/db"
jq -n \
    --arg pkgbase "bash" \
    --arg pkgname "bash" \
    --arg version "1.0.0-1" \
    '{
        schema: 1,
        pkgbase: $pkgbase,
        pkgname: $pkgname,
        version: $version,
        installed_at: "2026-01-01T00:00:00Z",
        aur_commit: "abc123",
        reason: "explicit",
        depends: []
    }' > "${SLEEP_AUR_STATE_DIR}/db/bash.json"

output=$("${ROOT}/src/sleep-aur" list 2>&1)
assert_contains "$output" "bash" "manifest"

printf '==> Update preserves dependency reason\n'
jq -n \
    --arg pkgname "dep-pkg" \
    --arg version "1.0-1" \
    '{
        schema: 1,
        pkgbase: $pkgname,
        pkgname: $pkgname,
        version: $version,
        installed_at: "2026-01-01T00:00:00Z",
        aur_commit: "abc123",
        reason: "dependency",
        depends: []
    }' > "${SLEEP_AUR_STATE_DIR}/db/dep-pkg.json"

capture="${TMP_ROOT}/update-args"
(
    # shellcheck source=/dev/null
    source "${ROOT}/src/lib/core.sh"
    # shellcheck source=/dev/null
    source "${ROOT}/src/lib/aur.sh"
    # shellcheck source=/dev/null
    source "${ROOT}/src/lib/ui.sh"
    # shellcheck source=/dev/null
    source "${ROOT}/src/lib/manifest.sh"
    # shellcheck source=/dev/null
    source "${ROOT}/src/lib/commands.sh"

    require_arch() { return 0; }
    require_cmds() { return 0; }
    acquire_lock() { return 0; }
    start_sudo_keepalive() { return 0; }
    manifest_prune() { return 0; }
    installed_version() { printf '1.0-1'; }
    version_compare() { printf '1'; }
    aur_info_json() {
        printf '{"type":"success","resultcount":1,"results":[{"Name":"dep-pkg","Version":"2.0-1"}]}'
    }
    pkg_build_and_install() { printf '%s\n' "$*" > "$capture"; }

    cmd_update --all >/dev/null 2>&1
)
capture_content=$(<"$capture")
assert_contains "$capture_content" "dep-pkg dependency 1 1" "update reason"

printf '==> Architecture dependencies\n'
printf 'CARCH="x86_64"\n' > "${TMP_ROOT}/makepkg.conf"
deps=$(
    # shellcheck source=/dev/null
    source "${ROOT}/src/lib/pkg.sh"
    makepkg() {
        printf 'pkgbase = demo\n\tdepends = common\n\tdepends_x86_64 = native\n'
        printf '\tmakedepends_aarch64 = foreign\n'
    }
    MAKEPKG_CONF="${TMP_ROOT}/makepkg.conf" collect_deps "$TMP_ROOT"
)
[[ $deps == $'common\nnative' ]] || fail "wrong dependencies: ${deps}"

printf '==> Review before building\n'
aur_repo="${TMP_ROOT}/aur-repo"
git init -q "$aur_repo"
printf 'pkgname=demo\npkgver=1\n' > "${aur_repo}/PKGBUILD"
printf 'post_install() { echo \033[31mhello; }\n' > "${aur_repo}/demo.install"
printf 'pkgbase = demo\n' > "${aur_repo}/.SRCINFO"
printf 'do-not-show\n' > "${TMP_ROOT}/outside"
ln -s "${TMP_ROOT}/outside" "${aur_repo}/link"
git -C "$aur_repo" add -A
(
    # shellcheck source=/dev/null
    source "${ROOT}/src/lib/ui.sh"
    # shellcheck source=/dev/null
    source "${ROOT}/src/lib/core.sh"
    # shellcheck source=/dev/null
    source "${ROOT}/src/lib/review.sh"

    shown="${TMP_ROOT}/shown"
    has_tty() { return 0; }
    open_pager() { cat -- "$1" > "$shown"; }
    prompt_yes_no() { return 0; }

    review() {
        rm -rf -- "${TMP_ROOT}/work" "$shown"
        mkdir -p "${TMP_ROOT}/work"
        review_package demo "$aur_repo" "${TMP_ROOT}/work" >/dev/null 2>&1
    }

    review || fail "first review failed"
    content=$(<"$shown")
    assert_contains "$content" "===== PKGBUILD =====" "first review"
    assert_contains "$content" "echo ?[31mhello" "install script"
    assert_contains "$content" "symbolic link to" "symlink"
    [[ $content != *"do-not-show"* ]] || fail "review followed a symlink"
    [[ $content != *".SRCINFO"* ]] || fail "review showed .SRCINFO"
    save_reviewed demo "${TMP_ROOT}/work"

    review || fail "unchanged review failed"
    [[ ! -e $shown ]] || fail "unchanged files were shown again"

    printf 'pkgname=demo\npkgver=2\n' > "${aur_repo}/PKGBUILD"
    review || fail "diff review failed"
    content=$(<"$shown")
    assert_contains "$content" "-pkgver=1" "diff"
    assert_contains "$content" "+pkgver=2" "diff"

    ASSUME_YES=1
    review || fail "-y did not skip the review"
    [[ ! -e $shown ]] || fail "-y showed the files"
    ASSUME_YES=0

    prompt_yes_no() { return 1; }
    if review; then fail "declined review continued"; fi

    has_tty() { return 1; }
    if review; then fail "review without a terminal continued"; fi
)

printf '==> Signing key copies match\n'
embedded=$(awk '
    !inside && sub(/^RELEASE_KEY="/, "") { inside = 1 }
    inside { last = sub(/"$/, ""); print; if (last) exit }
' "${ROOT}/installer.sh")
shipped=""
[[ ! -e ${ROOT}/src/release-key.asc ]] || shipped=$(<"${ROOT}/src/release-key.asc")
[[ $embedded == "$shipped" ]] || fail "installer.sh and src/release-key.asc differ"

printf '==> Release signature\n'
export GNUPGHOME="${TMP_ROOT}/gnupg"
mkdir -m 700 "$GNUPGHOME"
gpg --batch --quiet --passphrase '' --quick-gen-key 'test <test@localhost>' ed25519 sign never 2>/dev/null
signed="${TMP_ROOT}/signed"
mkdir -p "${signed}/release" "${signed}/root"
tar -czf "${signed}/release/sleep-aur.tar.gz" -C "${ROOT}/src" .
(cd "${signed}/release" && sha256sum sleep-aur.tar.gz > sleep-aur.tar.gz.sha256)
gpg --batch --quiet --detach-sign -o "${signed}/release/sleep-aur.tar.gz.sig" "${signed}/release/sleep-aur.tar.gz"
gpg --batch --armor --export > "${signed}/root/release-key.asc"

# The installer as it looks once a signing key is filled in.
awk -v keyfile="${signed}/root/release-key.asc" '
    $0 == "RELEASE_KEY=\"\"" {
        printf "RELEASE_KEY=\""
        while ((getline line < keyfile) > 0) print line
        print "\""
        next
    }
    # CI runs on Ubuntu, where the installer would stop before the check.
    $0 == "    require_arch_installer" { print "    :"; next }
    { print }
' "${ROOT}/installer.sh" > "${signed}/installer.sh"

cat > "${fake_bin}/curl" <<'EOF'
#!/usr/bin/env bash
destination=""
url=""
while (($# > 0)); do
    case "$1" in
        -o) destination=$2; shift ;;
        http*) url=$1 ;;
    esac
    shift
done
if [[ $destination == /dev/null ]]; then
    printf 'https://example.invalid/releases/tag/v%s' "$(<"$FAKE_VERSION")"
else
    cp -- "${FAKE_RELEASE}/${url##*/}" "$destination"
fi
EOF
chmod +x "${fake_bin}/curl"
install_signed() {
    PATH="${fake_bin}:${PATH}" FAKE_RELEASE="${signed}/release" FAKE_VERSION="${ROOT}/src/VERSION" \
        PREFIX="${signed}/prefix" bash "${signed}/installer.sh" --yes 2>&1
}
output=$(install_signed) || fail "signed release rejected: ${output}"
rm -rf -- "${signed:?}/prefix"

# Someone replaces the archive and its checksum, but cannot sign.
tar -czf "${signed}/release/sleep-aur.tar.gz" -C "${ROOT}/src" VERSION sleep-aur lib
(cd "${signed}/release" && sha256sum sleep-aur.tar.gz > sleep-aur.tar.gz.sha256)
if output=$(install_signed); then fail "tampered release installed"; fi
assert_contains "$output" "Signature verification failed" "tampered release"
[[ ! -e ${signed}/prefix/bin/sleep-aur ]] || fail "tampered release left files"

(
    # shellcheck source=/dev/null
    source "${ROOT}/src/lib/core.sh"
    require_cmds() { return 0; }
    SLEEP_AUR_ROOT="${signed}/root"
    if verify_signature "${signed}/release/sleep-aur.tar.gz" "${signed}/release/sleep-aur.tar.gz.sig"; then
        fail "self update accepted a tampered file"
    fi
)
# Only the agent of the throwaway keyring above.
gpgconf --homedir "$GNUPGHOME" --kill all 2>/dev/null || true
unset GNUPGHOME
rm -f "${fake_bin}/curl"

printf '==> Local installer\n'
PREFIX="${TMP_ROOT}/prefix" "${ROOT}/installer.sh" --local --yes >/dev/null
output=$("${TMP_ROOT}/prefix/bin/sleep-aur" --version)
expected=$(<"${ROOT}/src/VERSION")
assert_contains "$output" "$expected" "installed version"

printf '==> Already installed\n'
output=$(PREFIX="${TMP_ROOT}/prefix" "${ROOT}/installer.sh" --local --yes 2>&1)
assert_contains "$output" "already installed" "already-installed"
assert_contains "$output" "Nothing to do" "already-installed"

printf '==> Uninstall\n'
PREFIX="${TMP_ROOT}/prefix" "${ROOT}/installer.sh" --uninstall --yes >/dev/null
[[ ! -e "${TMP_ROOT}/prefix/bin/sleep-aur" ]] || fail "binary was not removed"

printf '\nAll smoke tests passed.\n'
