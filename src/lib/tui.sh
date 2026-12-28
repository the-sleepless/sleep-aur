#!/usr/bin/env bash

# Full-screen list picker and home menu, in plain Bash. Without a terminal, with
# -y or with SLEEP_AUR_UI=plain, callers use their numbered prompts instead.

TUI_ACTIVE=0
TUI_STTY=""
TUI_KEY=""
TUI_ITEMS=()
TUI_DETAILS=()
TUI_PICKED=()

tui_available() {
    [[ ${SLEEP_AUR_UI:-auto} != "plain" ]] || return 1
    [[ -t 0 && -t 2 && ${TERM:-dumb} != "dumb" ]] || return 1
    (( ! ASSUME_YES ))
}

tui_enter() {
    TUI_STTY=$(stty -g 2>/dev/null || true)
    stty -echo 2>/dev/null || true
    # Alternate screen, hidden cursor, no line wrapping.
    printf '\033[?1049h\033[?25l\033[?7l' >&2
    TUI_ACTIVE=1
}

# Also called by cleanup(), so Ctrl-C leaves the terminal as it was.
tui_leave() {
    (( TUI_ACTIVE )) || return 0
    printf '\033[?7h\033[?25h\033[?1049l' >&2
    [[ -z $TUI_STTY ]] || stty "$TUI_STTY" 2>/dev/null || true
    TUI_ACTIVE=0
}

tui_read_key() {
    local char=""
    local sequence=""

    TUI_KEY=""
    IFS= read -rsn1 char || return 1

    case "$char" in
        "") TUI_KEY="enter" ;;
        $'\t') TUI_KEY="tab" ;;
        $'\177'|$'\b') TUI_KEY="backspace" ;;
        $'\001') TUI_KEY="all" ;;
        $'\025') TUI_KEY="clear" ;;
        $'\016') TUI_KEY="down" ;;
        $'\020') TUI_KEY="up" ;;
        $'\033')
            while IFS= read -rsn1 -t 0.05 char; do
                sequence+=$char
                [[ ${#sequence} -ge 2 && $char == [A-Za-z~] ]] && break
            done
            case "$sequence" in
                "") TUI_KEY="escape" ;;
                "[A"|"OA") TUI_KEY="up" ;;
                "[B"|"OB") TUI_KEY="down" ;;
                "[5~") TUI_KEY="pageup" ;;
                "[6~") TUI_KEY="pagedown" ;;
                "[H"|"OH"|"[1~") TUI_KEY="home" ;;
                "[F"|"OF"|"[4~") TUI_KEY="end" ;;
                *) TUI_KEY="other" ;;
            esac
            ;;
        [[:cntrl:]]) TUI_KEY="other" ;;
        *) TUI_KEY="char:${char}" ;;
    esac
}

# tui_select <title> <multi: 0|1>
# Reads TUI_ITEMS and TUI_DETAILS; sets TUI_PICKED to the chosen indexes.
tui_select() {
    local title=$1
    local multi=$2
    local filter=""
    local cursor=0
    local top=0
    local rows=24
    local cols=80
    local height=0
    local i=0
    local index=0
    local word=""
    local haystack=""
    local screen=""
    local line=""
    local mark=""
    local detail=""
    local hint=""
    local -a shown=()
    local -a words=()
    local -A marked=()
    local changed=1

    TUI_PICKED=()
    (( ${#TUI_ITEMS[@]} > 0 )) || return 1
    tui_enter

    while true; do
        if (( changed )); then
            shown=()
            read -r -a words <<< "${filter,,}"
            for i in "${!TUI_ITEMS[@]}"; do
                haystack="${TUI_ITEMS[i],,} ${TUI_DETAILS[i]:-}"
                haystack=${haystack,,}
                for word in "${words[@]}"; do
                    [[ $haystack == *"$word"* ]] || continue 2
                done
                shown+=("$i")
            done
            cursor=0
            top=0
            changed=0
        fi

        read -r rows cols < <(stty size 2>/dev/null) || true
        [[ $rows =~ ^[0-9]+$ ]] && (( rows > 0 )) || rows=24
        [[ $cols =~ ^[0-9]+$ ]] && (( cols > 0 )) || cols=80
        height=$(( rows - 8 ))
        (( height < 3 )) && height=3

        (( cursor >= ${#shown[@]} )) && cursor=$(( ${#shown[@]} - 1 ))
        (( cursor < 0 )) && cursor=0
        (( cursor < top )) && top=$cursor
        (( cursor >= top + height )) && top=$(( cursor - height + 1 ))

        line="${title:0:cols}"
        screen=$'\033[H'"$(paint "$BOLD" "$line")"$'\033[K\n'
        screen+="Filter: ${filter}_  (${#shown[@]}/${#TUI_ITEMS[@]})"$'\033[K\n\033[K\n'

        for (( i = top; i < top + height; i++ )); do
            if (( i < ${#shown[@]} )); then
                index=${shown[i]}
                mark=""
                if (( multi )); then
                    mark="[ ] "
                    [[ -n ${marked[$index]:-} ]] && mark="[x] "
                fi
                line="${mark}${TUI_ITEMS[index]}"
                line=${line:0:cols-2}
                if (( i == cursor )); then
                    screen+="$(paint "$CYAN" "> ${line}")"
                else
                    screen+="  ${line}"
                fi
            fi
            screen+=$'\033[K\n'
        done

        detail=""
        (( ${#shown[@]} > 0 )) && detail=${TUI_DETAILS[${shown[cursor]}]:-}
        screen+=$'\033[K\n'"$(paint "$GRAY" "${detail:0:cols}")"$'\033[K\n'
        screen+="$(paint "$GRAY" "${detail:cols:cols}")"$'\033[K\n'

        hint="Up/Down move  Enter confirm  type to filter  Esc cancel"
        (( multi )) && hint="Up/Down move  Space mark  Ctrl-A all  Enter confirm  Esc cancel"
        screen+="$(paint "$GRAY" "${hint:0:cols}")"$'\033[K\033[J'
        printf '%s' "$screen" >&2

        if ! tui_read_key; then
            tui_leave
            return 1
        fi

        case "$TUI_KEY" in
            up) cursor=$(( cursor - 1 )) ;;
            down) cursor=$(( cursor + 1 )) ;;
            pageup) cursor=$(( cursor - height )) ;;
            pagedown) cursor=$(( cursor + height )) ;;
            home) cursor=0 ;;
            end) cursor=$(( ${#shown[@]} - 1 )) ;;
            backspace) filter=${filter%?}; changed=1 ;;
            clear) filter=""; changed=1 ;;
            tab|"char: ")
                if (( multi && ${#shown[@]} > 0 )); then
                    index=${shown[cursor]}
                    if [[ -n ${marked[$index]:-} ]]; then
                        unset "marked[$index]"
                    else
                        marked[$index]=1
                    fi
                    cursor=$(( cursor + 1 ))
                elif (( ! multi )); then
                    filter+=" "
                    changed=1
                fi
                ;;
            all)
                if (( multi )); then
                    for index in "${shown[@]}"; do
                        marked[$index]=1
                    done
                fi
                ;;
            char:*) filter+=${TUI_KEY#char:}; changed=1 ;;
            enter)
                if (( multi && ${#marked[@]} > 0 )); then
                    for i in "${!TUI_ITEMS[@]}"; do
                        [[ -n ${marked[$i]:-} ]] && TUI_PICKED+=("$i")
                    done
                    break
                elif (( ${#shown[@]} > 0 )); then
                    TUI_PICKED=("${shown[cursor]}")
                    break
                fi
                ;;
            escape)
                if [[ -n $filter ]]; then
                    filter=""
                    changed=1
                else
                    tui_leave
                    return 1
                fi
                ;;
        esac
    done

    tui_leave
}

tui_home() {
    local term=""
    local choice=0
    local -a command=()

    while true; do
        TUI_ITEMS=(
            "Search and install"
            "Update packages"
            "Remove packages"
            "Installed packages"
            "Build logs"
            "Clean temporary builds"
            "Help"
            "Command prompt"
            "Quit"
        )
        TUI_DETAILS=(
            "Find a package in the AUR, review it and build it."
            "Check the AUR for newer versions of your packages."
            "Choose managed packages to uninstall."
            "List the packages sleep-aur manages."
            "Open the log of a previous build."
            "Delete leftover build directories."
            "Show all commands and options."
            "Type commands at the aur> prompt."
            "Leave sleep-aur."
        )
        tui_select "sleep-aur ${SLEEP_AUR_VERSION}" 0 || return 0
        choice=${TUI_PICKED[0]}

        case "$choice" in
            0)
                read -r -e -p "Search the AUR: " term || return 0
                term=$(trim "$term")
                [[ -n $term ]] || continue
                command=(install "$term")
                ;;
            1) command=(update) ;;
            2) command=(remove --list) ;;
            3) command=(list) ;;
            4) command=(logs) ;;
            5) command=(clean builds) ;;
            6) command=(help) ;;
            7) repl; return 0 ;;
            *) return 0 ;;
        esac

        (
            trap cleanup EXIT
            dispatch "${command[@]}"
        ) || true
        read -r -p "Press Enter to go back to the menu. " term || return 0
    done
}
