# The picker's Ctrl-E (edit) and Ctrl-X (delete) keys. Deleting happens inside the picker itself: Ctrl-X turns
# the search line into a confirmation line, the user types the name there and presses Enter. It deletes the
# highlighted template, or, on the tab of an empty category (nothing to highlight), that category's folder.
# fzf runs the key handler (fzp _key) as a separate process for every press, so the current mode is kept in
# the file $FZP_STATE: its first line is "search" or "delete", its second line the template or folder. The
# file $FZP_STATE.error exists while a wrong name is shown, until the user types again.

# How long the "copied" and wrong-name notices stay. Each one starts a single background sleep, so nothing runs
# while the picker is idle.
notice_seconds=2

# The key hints shown while searching
picker_hints() { printf '%s' '↵ copy  ·  tab / shift-tab switch category  ·  ^E edit  ·  ^X delete  ·  esc quit'; }

# The fzf action $1 with argument $2, wrapped in a pair of delimiters that doesn't occur in $2 (a template
# called "notes (old)" would otherwise end the action early)
fzf_action() {
  local pair
  for pair in '()' '[]' '{}' '<>' '~~' '!!' '@@' '##' '%%' '^^' '&&' '**' ';;' '//' '||'; do
    if [[ "$2" != *"${pair:0:1}"* && "$2" != *"${pair:1:1}"* ]]; then
      printf '%s%s%s%s' "$1" "${pair:0:1}" "$2" "${pair:1:1}"
      return
    fi
  done
  # Every delimiter is taken: show the action without its argument rather than break the picker
  printf '%s()' "$1"
}

# Reads $FZP_STATE into state_mode and state_file
read_state() {
  state_mode=search state_file=""
  [[ -f "${FZP_STATE:-}" ]] || return 0
  { IFS= read -r state_mode; IFS= read -r state_file; } <"$FZP_STATE" || true
  [[ -n "$state_mode" ]] || state_mode=search
}

write_state() {
  printf '%s\n%s\n' "$1" "${2:-}" >"$FZP_STATE"
  rm -f "$FZP_STATE.error" "$FZP_STATE.copied" "$FZP_STATE.notice"
}

# Starts the timer of a notice just shown: a background sleep, then fzp _expire with this notice's id. The id
# is kept in $FZP_STATE.notice; anything that clears the notice earlier removes it, so a timer that's no longer
# current does nothing.
notice_actions() {
  local id="${EPOCHREALTIME/[.,]/}"
  [[ -n "$id" ]] || id="$SECONDS$RANDOM$RANDOM"
  printf '%s\n' "$id" >"$FZP_STATE.notice"
  fzf_action bg-transform "sleep $notice_seconds; $FZP_SELF _expire $id"
}

# Called by a notice's timer with its id ($1): when it's still the current notice, puts back the line that was
# there before it and the row's colours.
expire_main() {
  local state_mode state_file delete_name delete_label
  [[ -f "$FZP_STATE.notice" && "$(<"$FZP_STATE.notice")" == "$1" ]] || return 0
  rm -f "$FZP_STATE.notice" "$FZP_STATE.copied" "$FZP_STATE.error"
  read_state
  if [[ "$state_mode" == delete ]]; then
    delete_target "$state_file"
    fzf_action change-header "Type $delete_name to delete."
  else
    fzf_action change-header "$(picker_hints)"
  fi
  printf '+%s' "$(repaint_target_actions "$state_file")"
}

# The actions that redraw the list so the highlighted row shows its new colours (see list), with the cursor
# kept where it is (wait lets the new list load first, or pos would move the cursor in the old one). "nopos" leaves the cursor to fzf, for a query change; a number puts it on that row.
repaint_actions() {
  local pos="${FZF_POS:-}"
  [[ "${1:-}" == nopos ]] && pos=""
  [[ "${1:-}" =~ ^[0-9]+$ ]] && pos="$1"
  fzf_action reload "$FZP_SELF _list"
  [[ -n "$pos" ]] && printf '+wait+pos(%s)' "$pos"
  return 0
}

# The actions that reload the list and the category tabs after a change
reload_actions() {
  printf '%s+%s' "$(fzf_action reload "$FZP_SELF _list")" "$(fzf_action transform-footer "$FZP_SELF _tabs")"
}

# repaint_actions for delete target $1: an empty category has no row, so its tab in the footer is redrawn
# instead. $2 is passed on to repaint_actions.
repaint_target_actions() {
  if [[ -d "$1" ]]; then fzf_action transform-footer "$FZP_SELF _tabs"; else repaint_actions "${2:-}"; fi
}

# The actions that put the picker back to searching
search_actions() {
  write_state search
  printf 'enable-search+clear-query+%s+%s+%s' "$(fzf_action change-input-label ' search ')" \
    "$(fzf_action change-prompt '› ')" "$(fzf_action change-header "$(picker_hints)")"
}

# What has to be typed to delete $1, a template or an empty category folder: the template's name, or the
# folder's. Sets delete_name and delete_label (the red label over the search line).
delete_target() {
  if [[ -d "$1" ]]; then
    delete_name="$1"
    delete_label="delete category - $1"
  else
    delete_name="$(template_name "$1")"
    delete_label="delete - ${1%/*}/$delete_name"
  fi
}

# The actions that ask for the name of $1 (a template or an empty category) in the search line, with the
# optional error $2 above it. The label over the search line, in red, says which one; the line below only
# says what to type.
ask_name_actions() {
  local delete_name delete_label header
  delete_target "$1"
  header="Type $delete_name to delete."
  [[ -n "${2:-}" ]] && header=$'\e[31m'"$2"$'\e[0m  '"$header"
  printf 'disable-search+clear-query+%s+%s' "$(fzf_action change-input-label $' \e[1;31m'"$delete_label"$'\e[0m ')" \
    "$(fzf_action change-header "$header")"
}

# Whether category folder $1 is completely empty (hidden files count)
is_empty_dir() { [[ -d "$1" && -z "$(find "$1" -mindepth 1 -print -quit)" ]]; }

# Called by fzf for each bound key ($1) with the highlighted template ($2, may be empty) and the text in the
# search line ($3). Prints the fzf actions to run.
key_main() {
  local key="$1" item="${2:-}" query="${3:-}" state_mode state_file editor delete_name delete_label
  read_state
  case "$state_mode:$key" in
    search:enter)
      if [[ -z "${FZP_KEEP:-}" ]]; then printf accept; return 0; fi
      # -k: copy here and stay in the picker, saying so in the header
      [[ -f "$item" ]] || return 0
      if copy_template "$item" 2>/dev/null; then
        printf '%s\n' "$item" >"$FZP_STATE.copied"
        fzf_action change-header $'\e[32m'"Copied ${item%/*}/$(template_name "$item")"$'\e[0m  '"$(picker_hints)"
        printf '+%s+%s' "$(repaint_actions)" "$(notice_actions)"
      elif clipboard_tool >/dev/null; then
        fzf_action change-header $'\e[31mCopy failed.\e[0m  '"$(picker_hints)"
      else
        fzf_action change-header $'\e[31mCopy failed: no clipboard tool.\e[0m  '"$(picker_hints)"
      fi ;;
    # The "copied" message goes away when the cursor moves or the query changes. Repainting the row puts the
    # focus back on the copied row, which isn't a move.
    search:focus | search:change)
      [[ -f "$FZP_STATE.copied" ]] || return 0
      [[ "$key" == focus && "$(<"$FZP_STATE.copied")" == "$item" ]] && return 0
      rm -f "$FZP_STATE.copied" "$FZP_STATE.notice"
      fzf_action change-header "$(picker_hints)"
      printf '+%s' "$(repaint_actions "$([[ "$key" == change ]] && echo nopos)")" ;;
    search:esc) printf abort ;;
    search:tab | search:btab)
      cycle "$([[ "$key" == tab ]] && echo 1 || echo -1)"
      printf '%s+first' "$(reload_actions)" ;;
    # A click on a category tab in the footer selects it, like tab
    search:click-footer)
      item="$(tab_at "${FZF_CLICK_FOOTER_LINE:-0}" "${FZF_CLICK_FOOTER_COLUMN:-0}")" || return 0
      printf '%s\n' "$item" >"$FZP_TAB"
      printf '%s+first' "$(reload_actions)" ;;
    search:ctrl-e)
      [[ -f "$item" ]] || return 0
      if ! editor="$(editor_command)"; then
        fzf_action change-header $'\e[31m'"$(editor_problem "$editor")"$'\e[0m'
        return 0
      fi
      printf '%s+%s+refresh-preview' "$(fzf_action execute "$FZP_SELF _edit $(printf '%q' "$item")")" \
        "$(reload_actions)" ;;
    search:ctrl-x)
      # Nothing highlighted: only the tab of an empty category (reached with tab) can be deleted
      if [[ ! -f "$item" ]]; then
        item="$(active_tab)"
        [[ "$item" != all ]] && is_empty_dir "$item" || return 0
      fi
      write_state delete "$item"
      ask_name_actions "$item"
      # The search line is cleared, so the list comes back whole: the cursor goes to the template's row in it
      printf '+%s' "$(repaint_target_actions "$item" "$(row_of "$item")")" ;;

    delete:enter)
      if [[ ! -e "$state_file" ]]; then search_actions; printf '+%s' "$(repaint_actions)"; return 0; fi
      delete_target "$state_file"
      if [[ "$query" != "$delete_name" ]]; then
        ask_name_actions "$state_file" "That isn't the name."
        : >"$FZP_STATE.error"
        printf '+%s+%s' "$(repaint_target_actions "$state_file")" "$(notice_actions)"
        return 0
      fi
      if [[ -d "$state_file" ]]; then rmdir -- "$state_file" 2>/dev/null || true; else rm -- "$state_file"; fi
      search_actions
      printf '+%s' "$(reload_actions)" ;;

    delete:esc) search_actions; printf '+%s' "$(repaint_target_actions "$state_file")" ;;
    # Typing again after a wrong name: the error goes away
    delete:change)
      [[ -n "$query" && -f "$FZP_STATE.error" ]] || return 0
      rm -f "$FZP_STATE.error" "$FZP_STATE.notice"
      delete_target "$state_file"
      fzf_action change-header "Type $delete_name to delete."
      printf '+%s' "$(repaint_target_actions "$state_file")" ;;
    # Other keys do nothing while confirming
    *) ;;
  esac
}

# Opens template $1 in the user's editor; fzp's picker comes back when it closes
edit_main() {
  local file="$1" editor
  [[ -f "$file" ]] || return 0
  editor="$(editor_command)" || return 0
  # Unquoted on purpose, so an editor like "code --wait" works
  $editor "$file" || true
}
