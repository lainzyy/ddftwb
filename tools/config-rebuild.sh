#!/bin/bash
# 2026//ddftwb
# Private config staging and recovery shared by generated protocol configs.
config_rebuild_begin() {
    umask 077
    _REBUILD_LIVE="$1"
    _REBUILD_UNIT="$2"
    _REBUILD_PROTO="$3"
    _REBUILD_PORT="$4"
    _REBUILD_PROMOTED=0
    _REBUILD_ACTIVE=0
    [[ ! -L "$_REBUILD_LIVE" ]] || {
        echo "ERROR: refusing to replace a symlinked config." >&2
        return 1
    }
    mkdir -p "$(dirname "$_REBUILD_LIVE")" || return 1
    _REBUILD_STAGE=$(mktemp -d "$(dirname "$_REBUILD_LIVE")/.rebuild.XXXXXX") || return 1
    if [[ -f "$_REBUILD_LIVE" ]] && ! cp -p "$_REBUILD_LIVE" "$_REBUILD_STAGE/previous"; then
        rm -rf -- "$_REBUILD_STAGE"
        return 1
    fi
    systemctl is-active --quiet "$_REBUILD_UNIT" 2>/dev/null && _REBUILD_ACTIVE=1
    trap 'config_rebuild_finish $?' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    return 0
}

# Keep every nonempty DB row or reject the candidate; never silently drop users.
config_rebuild_records() {
    jq -Rne --argjson fields "$2" '
        [inputs | select(test("^\\s*$") | not) | [scan("\\S+")]]
        | if all(.[]; length == $fields
                 and (.[0] | test("^[a-zA-Z0-9_-]{3,32}$"))
                 and (.[-1] | test("^([0-9]{4}-[0-9]{2}-[0-9]{2}|unlimited)$")))
             and (map(.[0]) | length == (unique | length))
          then . else error("Malformed or duplicate account record") end
    ' "$1"
}

config_rebuild_apply() {
    local candidate="$1" flags=-uln _attempt
    shift
    [[ $# == 0 || ($# == 1 && "$1" == --no-restart) ]] || {
        echo "ERROR: unsupported rebuild arguments." >&2
        return 1
    }
    chmod 600 "$candidate" && mv -f -- "$candidate" "$_REBUILD_LIVE" || return 1
    _REBUILD_PROMOTED=1
    [[ "${1:-}" != --no-restart ]] || return 0
    systemctl restart "$_REBUILD_UNIT" || return 1
    [[ "$_REBUILD_PROTO" != tcp ]] || flags=-tln
    for _attempt in {1..30}; do
        if systemctl is-active --quiet "$_REBUILD_UNIT" 2>/dev/null && ss "$flags" 2>/dev/null | grep -q ":$_REBUILD_PORT "; then return 0; fi
        sleep 1
    done
    echo "ERROR: $_REBUILD_UNIT did not become active and listen on $_REBUILD_PROTO $_REBUILD_PORT." >&2
    return 1
}

config_rebuild_finish() {
    local rc="$1" failed=0
    trap - EXIT HUP INT TERM
    if ((rc != 0 && _REBUILD_PROMOTED)); then
        if [[ -f "$_REBUILD_STAGE/previous" ]]; then
            cp -p "$_REBUILD_STAGE/previous" "$_REBUILD_STAGE/restore" && mv -f "$_REBUILD_STAGE/restore" "$_REBUILD_LIVE" || failed=1
        else
            rm -f -- "$_REBUILD_LIVE" || failed=1
        fi
        if ((_REBUILD_ACTIVE)); then
            systemctl restart "$_REBUILD_UNIT" >/dev/null 2>&1 || failed=1
            if [[ "$_REBUILD_UNIT" == mita ]]; then mita start >/dev/null 2>&1 || failed=1; fi
        else
            systemctl stop "$_REBUILD_UNIT" >/dev/null 2>&1 || failed=1
        fi
        if ((failed)); then echo "ERROR: config recovery incomplete; private backup: $_REBUILD_STAGE" >&2; fi
    fi
    if ((! failed)); then rm -rf -- "$_REBUILD_STAGE"; fi
    return "$rc"
}
