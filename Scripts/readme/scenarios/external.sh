# The external information panel, looking the candidate up on Wikipedia.
# myim brings no page of its own, so one is defined only while recording;
# the user's own external-information.js, or its absence, is put back with
# the rest of the data afterwards
scenario_enables=(externalInformationPanel)
scenario_changes_data=1

scenario_prepare() {
    # Left out of use by the user, it would show nothing
    defaults read "$myim_domain" DisabledJavaScriptExtensionFileNames 2>/dev/null \
        | grep -q "external-information.js" && return 1
    cat > "$data_root/extensions/external-information.js" <<'JAVASCRIPT'
// @myim-prefix __myim_config__
// @myim-url https://ja.wikipedia.org/w/index.php?search=%s

function candidates(context) {
  return []
}
JAVASCRIPT
}

capture_external() {
    scenario_record "$1" 9 || return 1
    sleep 0.4
    type_text "ringo" || return 1
    sleep 0.8
    press 48 || return 1
    sleep 5
    press 36 || return 1
    sleep 0.8
    scenario_wait_recording || return 1
    [[ -n "$(editor_text)" && "$(editor_text)" != *ringo* ]]
}
