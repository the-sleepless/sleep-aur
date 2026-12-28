#!/usr/bin/env bash

# Review of an AUR repository before it is built. A PKGBUILD runs as the user
# (even "makepkg --printsrcinfo" executes it) and .install files run as root,
# so this has to happen before anything reads them.

has_tty() {
    [[ -t 0 ]]
}

reviewed_dir() {
    printf '%s/reviewed/%s' "$STATE_DIR" "$1"
}

# Plain copy of what the repository tracks. Symbolic links are recorded as text
# so that nothing outside the clone is ever read through them.
snapshot_sources() {
    local src=$1
    local dest=$2
    local list="${2}.files"
    local file=""

    mkdir -p -- "$dest" || return 1
    git -C "$src" ls-files -z -- . ':(exclude).SRCINFO' >"$list" || return 1

    while IFS= read -r -d '' file; do
        mkdir -p -- "$(dirname -- "${dest}/${file}")" || return 1
        if [[ -L ${src}/${file} ]]; then
            printf 'symbolic link to %s\n' "$(readlink -- "${src}/${file}")" >"${dest}/${file}" || return 1
        elif [[ -f ${src}/${file} ]]; then
            cp -- "${src}/${file}" "${dest}/${file}" || return 1
        fi
    done <"$list"
}

# Keeps escape sequences in package files away from the terminal.
strip_control_chars() {
    LC_ALL=C tr '\000-\010\013-\037\177' '?'
}

print_source_file() {
    local dir=$1
    local name=$2

    printf '===== %s =====\n' "$name"
    if [[ -s ${dir}/${name} ]] && ! LC_ALL=C grep -Iq '' "${dir}/${name}"; then
        printf '(binary file, %s bytes)\n' "$(wc -c <"${dir}/${name}")"
    else
        cat -- "${dir}/${name}"
    fi
    printf '\n'
}

# PKGBUILD and install scripts first: they are what runs.
print_sources() {
    local dir=$1
    local file=""
    local -a first=()
    local -a rest=()

    while IFS= read -r -d '' file; do
        file=${file#./}
        case "$file" in
            PKGBUILD) first=("$file" "${first[@]}") ;;
            *.install) first+=("$file") ;;
            *) rest+=("$file") ;;
        esac
    done < <(cd "$dir" && find . -type f -print0 | LC_ALL=C sort -z)

    for file in "${first[@]}" "${rest[@]}"; do
        print_source_file "$dir" "$file"
    done
}

# Shows the files of a new package, or what changed since the version that was
# last built. Returns 1 when the build must not go on.
review_package() {
    local pkgbase=$1
    local src=$2
    local work=$3
    local snapshot="${work}/new"
    local report="${work}/review.txt"
    local previous=""
    local show=1
    local rc=0

    # Taken before --edit, so later diffs compare against what the AUR shipped.
    if ! snapshot_sources "$src" "$snapshot"; then
        log_error "Could not read the files of ${pkgbase}."
        return 1
    fi

    (( ASSUME_YES )) && show=0
    [[ ${SLEEP_AUR_REVIEW:-1} == 0 ]] && show=0
    previous=$(reviewed_dir "$pkgbase")

    if (( show )) && [[ -d $previous ]]; then
        cp -R -- "$previous" "${work}/old" || return 1
        (cd "$work" && LC_ALL=C diff -ruN old new) >"${report}.raw" || rc=$?
        if (( rc > 1 )); then
            log_error "Could not compare the files of ${pkgbase}."
            return 1
        fi
        if (( rc == 0 )); then
            log_info "${pkgbase}: files unchanged since the last build."
            show=0
        fi
    elif (( show )); then
        print_sources "$snapshot" >"${report}.raw" || return 1
    fi

    (( show || EDIT_PKGBUILD )) || return 0

    if (( ! ASSUME_YES )) && ! has_tty; then
        log_error "No terminal to review ${pkgbase}. Use -y to build without review."
        return 1
    fi

    if (( show )); then
        if [[ -d $previous ]]; then
            log_info "Changes in ${pkgbase} since the last build:"
        else
            log_info "Review the files of ${pkgbase} before it is built."
        fi
        strip_control_chars <"${report}.raw" >"$report" || return 1
        open_pager "$report" || return 1
    fi

    if (( EDIT_PKGBUILD )); then
        "${EDITOR:-vi}" "${src}/PKGBUILD" || true
    fi

    if ! prompt_yes_no "Continue building ${pkgbase}?" "y"; then
        log_warn "Build cancelled."
        return 1
    fi
}

# Called after a successful install: the next review is a diff against this.
save_reviewed() {
    local pkgbase=$1
    local work=$2
    local target=""

    [[ -d ${work}/new && $pkgbase != .* ]] || return 0
    target=$(reviewed_dir "$pkgbase")

    mkdir -p -- "${target%/*}" || return 1
    rm -rf -- "$target"
    cp -R -- "${work}/new" "$target"
}
