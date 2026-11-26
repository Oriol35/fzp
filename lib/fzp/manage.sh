# The picker's Ctrl-E (edit) and Ctrl-X (delete) keys. fzf hands the terminal over to these callbacks with
# execute(...), so they draw a small box in the middle of the cleared screen and read keys one by one.

# A run of $1 copies of the character $2
repeat_char() {
  local s
  printf -v s '%*s' "$1" ''
  printf '%s' "${s// /$2}"
}

# Clears the screen and draws a box centered in it: title $1, then one row per other argument. Rows wider
# than the terminal are cut. The cursor is left at the end of the last row, where the user types.
popup() {
  local title="$1" cols rows width=0 line top left inner i last
  shift
  cols="$(tput cols 2>/dev/null)" || cols=80
  rows="$(tput lines 2>/dev/null)" || rows=24
  for line in "$@"; do (( ${#line} > width )) && width=${#line}; done
  (( ${#title} + 2 > width )) && width=$(( ${#title} + 2 ))
  (( width > cols - 4 )) && width=$(( cols - 4 ))
  (( width < 1 )) && width=1
  inner=$(( width + 2 ))
  title="${title:0:$(( inner > 3 ? inner - 3 : 0 ))}"
  top=$(( (rows - $# - 2) / 2 + 1 ))
  left=$(( (cols - width - 4) / 2 + 1 ))
  (( top < 1 )) && top=1
  (( left < 1 )) && left=1

  printf '\e[H\e[2J'
  printf '\e[%d;%dH╭─ \e[1;36m%s\e[0m %s╮' "$top" "$left" "$title" "$(repeat_char $(( inner - ${#title} - 3 )) ─)"
  i=0
  for line in "$@"; do
    i=$((i + 1))
    line="${line:0:width}"
    printf '\e[%d;%dH│ %s%*s │' $(( top + i )) "$left" "$line" $(( width - ${#line} )) ''
  done
  printf '\e[%d;%dH╰%s╯' $(( top + i + 1 )) "$left" "$(repeat_char "$inner" ─)"
  last="${*: -1}"
  last="${last:0:width}"
  printf '\e[%d;%dH' $(( top + i )) $(( left + 2 + ${#last} ))
}

# Shows popup $1 (title) with rows $2... and a "› " row below them where the user types; the box is drawn
# again after each key. Enter returns 0 with the text in popup_input. A lone Esc, or the end of the input,
# returns 1. Arrow and other special keys send Esc followed by more characters: those are skipped.
popup_read_line() {
  local key rest
  popup_input=""
  while :; do
    popup "$@" "› $popup_input"
    IFS= read -rsn1 -d '' key || return 1
    case "$key" in
      $'\n' | $'\r') return 0 ;;
      $'\x7f' | $'\b') popup_input="${popup_input%?}" ;;
      $'\e')
        IFS= read -rsn1 -d '' -t 0.05 rest || return 1
        if [[ "$rest" == [\[O] ]]; then
          while IFS= read -rsn1 -d '' -t 0.05 rest && [[ "$rest" != [A-Za-z~] ]]; do :; done
        fi ;;
      *) [[ "$key" == [[:print:]] ]] && popup_input+="$key" ;;
    esac
  done
}

# Reads one key into popup_key; fails at the end of the input
popup_read_key() { IFS= read -rsn1 -d '' popup_key; }

# Deletes template $1 (<category>/<file>, relative to the templates folder) once its name is typed, then
# offers to delete its category folder when nothing is left in it
delete_main() {
  local file="$1" name category error=()
  [[ -f "$file" ]] || return 0
  name="$(template_name "$file")"
  category="${file%%/*}"
  while :; do
    popup_read_line "Delete template" "Type $name to delete it." "esc cancels" "${error[@]}" || return 0
    [[ "$popup_input" == "$name" ]] && break
    error=("That isn't the name. Try again.")
  done
  rm -- "$file"
  [[ -d "$category" && -z "$(find "$category" -mindepth 1 -print -quit)" ]] || return 0
  popup "Delete folder" "$category is empty now. Delete it? [y/N]"
  popup_read_key || return 0
  [[ "$popup_key" == [yY] ]] && rmdir -- "$category"
  return 0
}

# Opens template $1 in the user's editor; fzp's picker comes back when it closes
edit_main() {
  local file="$1" editor
  [[ -f "$file" ]] || return 0
  if ! editor="$(editor_command)"; then
    popup "Edit template" "The editor \"$editor\" wasn't found." "Set VISUAL or EDITOR." "Press any key."
    popup_read_key || true
    return 0
  fi
  # Unquoted on purpose, so VISUAL="code --wait" works
  $editor "$file" || true
}
