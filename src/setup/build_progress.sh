# setup/build_progress.sh — honest progress for image builds.
#
# Smart rebuilds weigh each step by its fixed time in build-timings-smart.tsv
# (next to this file), so the percentage follows real work and "~2 min left"
# comes from the fixed total. Nothing is measured or saved.
#   docker build  — steps are BuildKit's "#21 [17/23] RUN …" blocks; their
#                   own timestamps ("#21 230.4 …", "#21 DONE 680.1s") give the
#                   time, and steps that run side by side are handled.
#   docker exec   — (smart rebuild) steps are the install scripts' section
#                   lines ("[DEVPACK] SECURITY group"), timed by the clock.
# Full builds have no fixed times: they show "step 7 of 23" and the time spent
# so far instead of a made-up percentage.
# macOS bash 3.2-safe: indexed arrays only, regexes kept in variables.

_BP_RE_HEAD='^#([0-9]+) \[([^]]*)\] (.+)$'
_BP_RE_DONE='^#([0-9]+) DONE ([0-9]+)'
_BP_RE_CACHED='^#([0-9]+) CACHED'
_BP_RE_TIME='^#([0-9]+) ([0-9]+)\.[0-9]+ (.*)$'
_BP_RE_NUM='([0-9]+)/([0-9]+)'

# _build_progress_start NAME — reset state; a smart-* build loads the fixed times.
_build_progress_start() {
    _BP_NAME="$1" _BP_SEEN=0 _BP_PCT=0 _BP_BEGIN=$SECONDS _BP_STEPS_OF=0 _BP_SEQ=""
    _BP_KEY=() _BP_DONE=() _BP_EL=() _BP_START=() _BP_CACHED=() _BP_EXP=() _BP_NUMBERED=()
    _BH_KEYS=() _BH_SECS=() _BH_TOTAL=0 _BH_WALL=0
    local file="$SCRIPT_DIR/setup/build-timings-smart.tsv" k s
    case "$1" in smart-*) ;; *) return 0 ;; esac
    while IFS=$'\t' read -r s k; do
        [ -n "$k" ] || continue
        if [ "$k" = "wall" ]; then
            _BH_WALL="$s"
            continue
        fi
        _BH_KEYS[${#_BH_KEYS[@]}]="$k"
        _BH_SECS[${#_BH_SECS[@]}]="$s"
        _BH_TOTAL=$(( _BH_TOTAL + s ))
    done < "$file"
}

# _build_expected KEY — seconds KEY took last time, or -1.
_build_expected() {
    local i
    for (( i = 0; i < ${#_BH_KEYS[@]}; i++ )); do
        [ "${_BH_KEYS[$i]}" = "$1" ] && { printf '%d' "${_BH_SECS[$i]}"; return 0; }
    done
    printf '%d' -1
}

# _build_open ID KEY — a step begins (smart rebuild: the previous one ends).
_build_open() {
    _BP_KEY[$1]="$2"
    _BP_DONE[$1]=0
    _BP_EL[$1]=0
    _BP_START[$1]=$SECONDS
    _BP_CACHED[$1]=0
    _BP_EXP[$1]="$(_build_expected "$2")"
}

# _build_track FILE — read the build log lines that arrived since last tick.
_build_track() {
    local log="$1" total line c id key
    total=$(wc -l < "$log" | tr -d ' ')
    [ "$total" -gt "$_BP_SEEN" ] || return 0
    while IFS= read -r line; do
        c="${line#\[DOCKER\] }"
        if [[ "$c" =~ $_BP_RE_HEAD ]]; then
            id="${BASH_REMATCH[1]}"
            _build_open "$id" "step: ${BASH_REMATCH[3]:0:90}"
            if [[ "${BASH_REMATCH[2]}" =~ $_BP_RE_NUM ]]; then
                _BP_STEPS_OF="${BASH_REMATCH[2]}"
                _BP_NUMBERED[$id]=1
            fi
        elif [[ "$c" =~ $_BP_RE_DONE ]]; then
            id="${BASH_REMATCH[1]}"
            _BP_DONE[$id]=1
            _BP_EL[$id]="${BASH_REMATCH[2]}"
        elif [[ "$c" =~ $_BP_RE_CACHED ]]; then
            id="${BASH_REMATCH[1]}"
            _BP_DONE[$id]=1
            _BP_CACHED[$id]=1
        elif [[ "$c" =~ $_BP_RE_TIME ]]; then
            _BP_EL[${BASH_REMATCH[1]}]="${BASH_REMATCH[2]}"
        else
            case "$c" in
                "[DEVPACK] "*|"[CLI] "*)
                    # Smart rebuild: a section line ends the previous step.
                    # Digits become "#" so a new version is still the same step.
                    key="$(printf '%s' "${c:0:70}" | tr -s '0-9' '#')"
                    if [ -n "$_BP_SEQ" ]; then
                        _BP_DONE[$_BP_SEQ]=1
                        _BP_EL[$_BP_SEQ]=$(( SECONDS - _BP_START[_BP_SEQ] ))
                    fi
                    _BP_SEQ=$(( ${_BP_SEQ:-1000} + 1 ))
                    _build_open "$_BP_SEQ" "$key"
                    ;;
            esac
        fi
    done < <(sed -n "$(( _BP_SEEN + 1 )),${total}p" "$log")
    _BP_SEEN="$total"
}

# _build_status — text after the spinner: "57% · ~4 min left", or on a full
# build "step 7 of 23 · 2:13 so far".
_build_status() {
    local id exp el work=0 sum="$_BH_TOTAL" done_n=0 pct left wall
    for id in "${!_BP_KEY[@]}"; do
        [ "${_BP_DONE[$id]}" = 1 ] && [ "${_BP_NUMBERED[$id]:-}" = 1 ] && done_n=$(( done_n + 1 ))
        [ "$_BH_TOTAL" -gt 0 ] || continue
        exp="${_BP_EXP[$id]}"
        el="${_BP_EL[$id]}"
        [ "$id" = "$_BP_SEQ" ] && [ "${_BP_DONE[$id]}" != 1 ] && el=$(( SECONDS - _BP_START[id] ))
        if [ "$exp" -lt 0 ]; then
            # New step: count what it has taken so far on both sides.
            work=$(( work + el ))
            sum=$(( sum + el ))
        elif [ "${_BP_DONE[$id]}" = 1 ]; then
            work=$(( work + exp ))
        else
            [ "$el" -gt "$exp" ] && el="$exp"
            work=$(( work + el ))
        fi
    done
    if [ "$_BH_TOTAL" -gt 0 ]; then
        pct=$(( work * 100 / sum ))
        [ "$pct" -gt 99 ] && pct=99
        [ "$pct" -lt "$_BP_PCT" ] && pct="$_BP_PCT"
        _BP_PCT="$pct"
        wall="$_BH_WALL"
        [ "$wall" -gt 0 ] || wall="$_BH_TOTAL"
        left=$(( (wall * (100 - pct) / 100 + 59) / 60 ))
        if [ "$left" -le 1 ]; then
            printf '%d%% · under a minute left' "$pct"
        else
            printf '%d%% · ~%d min left' "$pct" "$left"
        fi
    else
        el=$(( SECONDS - _BP_BEGIN ))
        [ "$_BP_STEPS_OF" -gt 0 ] && printf 'step %d of %d · ' "$done_n" "$_BP_STEPS_OF"
        printf '%d:%02d so far' $(( el / 60 )) $(( el % 60 ))
    fi
}
