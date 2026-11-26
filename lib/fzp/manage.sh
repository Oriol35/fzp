# The picker's Ctrl-E (edit) and Ctrl-X (delete) keys. Deleting happens inside the picker itself: Ctrl-X turns
# the search line into a confirmation line, the user types the template's name there and presses Enter.
# fzf runs the key handler (fzp _key) as a separate process for every press, so the current mode is kept in
# the file $FZP_STATE: its first line is "search", "delete" or "folder", its second line the template. The
# file $FZP_STATE.error exists while a wrong name is shown, until the user types again.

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
  rm -f "$FZP_STATE.error"
}

# The actions that reload the list and the category tabs after a change
reload_actions() {
  printf '%s+%s' "$(fzf_action reload "$FZP_SELF _list")" "$(fzf_action transform-footer "$FZP_SELF _tabs")"
}

# The actions that put the picker back to searching
search_actions() {
  write_state search
  printf 'enable-search+clear-query+%s+%s+%s' "$(fzf_action change-input-label ' search ')" \
    "$(fzf_action change-prompt '› ')" "$(fzf_action change-header "$(picker_hints)")"
}

# The actions that ask for template $1's name in the search line, with the optional error $2 above it. The
# label over the search line, in red, says which template; the line below only says what to type.
ask_name_actions() {
  local name header
  name="$(template_name "$1")"
  header="Type $name to delete."
  [[ -n "${2:-}" ]] && header=$'\e[31m'"$2"$'\e[0m  '"$header"
  printf 'disable-search+clear-query+%s+%s' "$(fzf_action change-input-label $' \e[1;31m'"delete - ${1%/*}/$name"$'\e[0m ')" \
    "$(fzf_action change-header "$header")"
}

# Called by fzf for each bound key ($1) with the highlighted template ($2, may be empty) and the text in the
# search line ($3). Prints the fzf actions to run.
key_main() {
  local key="$1" item="${2:-}" query="${3:-}" state_mode state_file editor
  read_state
  case "$state_mode:$key" in
    search:enter) printf accept ;;
    search:esc) printf abort ;;
    search:tab | search:btab)
      cycle "$([[ "$key" == tab ]] && echo 1 || echo -1)"
      printf '%s+first' "$(reload_actions)" ;;
    search:ctrl-e)
      [[ -f "$item" ]] || return 0
      if ! editor="$(editor_command)"; then
        fzf_action change-header $'\e[31m'"The editor \"$editor\" wasn't found. Set VISUAL or EDITOR."$'\e[0m'
        return 0
      fi
      printf '%s+%s+refresh-preview' "$(fzf_action execute "$FZP_SELF _edit $(printf '%q' "$item")")" \
        "$(reload_actions)" ;;
    search:ctrl-x)
      [[ -f "$item" ]] || return 0
      write_state delete "$item"
      ask_name_actions "$item" ;;

    delete:enter)
      if [[ ! -f "$state_file" ]]; then search_actions; return 0; fi
      if [[ "$query" != "$(template_name "$state_file")" ]]; then
        ask_name_actions "$state_file" "That isn't the name."
        : >"$FZP_STATE.error"
        return 0
      fi
      rm -- "$state_file"
      delete_folder_prompt "${state_file%%/*}" || search_actions
      printf '+%s' "$(reload_actions)" ;;

    folder:enter)
      [[ "$query" == [yY] && -d "$state_file" ]] && rmdir -- "$state_file"
      search_actions
      printf '+%s' "$(reload_actions)" ;;

    delete:esc | folder:esc) search_actions ;;
    # Typing again after a wrong name: the error goes away
    delete:change)
      [[ -n "$query" && -f "$FZP_STATE.error" ]] || return 0
      rm -f "$FZP_STATE.error"
      fzf_action change-header "Type $(template_name "$state_file") to delete." ;;
    # Other keys do nothing while confirming
    *) ;;
  esac
}

# When folder $1 is completely empty, prints the actions that ask whether to delete it too; fails otherwise
delete_folder_prompt() {
  [[ -d "$1" && -z "$(find "$1" -mindepth 1 -print -quit)" ]] || return 1
  write_state folder "$1"
  printf 'clear-query+%s+%s' "$(fzf_action change-input-label $' \e[1;31m'"delete folder - $1"$'\e[0m ')" \
    "$(fzf_action change-header "It's empty now. Type y to delete it too.")"
}

# Opens template $1 in the user's editor; fzp's picker comes back when it closes
edit_main() {
  local file="$1" editor
  [[ -f "$file" ]] || return 0
  editor="$(editor_command)" || return 0
  # Unquoted on purpose, so VISUAL="code --wait" works
  $editor "$file" || true
}
