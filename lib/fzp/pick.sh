# `fzp`: pick a template and copy its body (everything after the description line) to the
# clipboard. Tab / Shift-Tab switch category tabs. fzf runs the tab callbacks as separate
# processes, so the active tab is kept in the file $FZP_TAB.

# The active tab, from the file $FZP_TAB. When its folder is gone (deleted from the picker), it's "all" again.
active_tab() {
  local active
  active="$(<"$FZP_TAB")"
  if [[ "$active" != all && ! -d "$active" ]]; then
    active=all
    echo all >"$FZP_TAB"
  fi
  printf '%s\n' "$active"
}

# Category tabs, with the active one highlighted
tabs() {
  local active c line="" cats
  active="$(active_tab)"
  mapfile -t cats < <(echo all; categories)
  for c in "${cats[@]}"; do
    if [[ "$c" == "$active" ]]; then
      line+=$'\e[1;30;46m '"$c"$' \e[0m  '
    else
      line+=$'\e[2m '"$c"$' \e[0m  '
    fi
  done
  printf '%s\n' "$line"
}

# One row per template in the active tab: <path> TAB <category> TAB <name> TAB <description>.
# Category and name stay frozen while the description scrolls to the match. Names are padded
# with U+2800 (braille blank) because fzf trims trailing spaces in frozen fields.
list() {
  local active f files=() name width=0 cat_width=0 pad category
  active="$(active_tab)"
  while IFS= read -r f; do
    [[ "$active" == all || "$f" == "$active/"* ]] || continue
    files+=("$f")
    name="$(template_name "$f")"
    (( ${#name} > width )) && width=${#name}
    category="${f%%/*}"
    (( ${#category} > cat_width )) && cat_width=${#category}
  done < <(template_files)
  for f in "${files[@]}"; do
    name="$(template_name "$f")"
    printf -v pad '%*s' $(( width + 2 - ${#name} )) ''
    pad="${pad// /$'\xe2\xa0\x80'}"
    category=""
    [[ "$active" == all ]] && printf -v category '\e[36m%-*s\e[0m' $(( cat_width + 2 )) "${f%%/*}"
    printf '%s\t%s\t%s%s\t\e[2m%s\e[0m\n' "$f" "$category" "$name" "$pad" "$(template_description "$f")"
  done
}

# Move the active tab by $1 steps (1 = next, -1 = previous)
cycle() {
  local cats active i
  mapfile -t cats < <(echo all; categories)
  active="$(active_tab)"
  for i in "${!cats[@]}"; do [[ "${cats[i]}" == "$active" ]] && break; done
  echo "${cats[(i + $1 + ${#cats[@]}) % ${#cats[@]}]}" >"$FZP_TAB"
}

# Copies template $1's body to the clipboard
copy_template() { template_body "$1" | copy_to_clipboard; }

pick_main() {
  local entries refresh switch label choice file status=0
  enter_templates_dir
  export FZP_TAB
  FZP_TAB="$(mktemp)"
  trap 'rm -f "$FZP_TAB"' EXIT
  echo all >"$FZP_TAB"

  entries="$(list)"
  [[ -n "$entries" ]] || { echo "fzp: no templates in $(shorten_home "$templates_dir") yet. \"fzp add\" saves one." >&2; exit 1; }

  refresh="reload($FZP_SELF _list)+transform-footer($FZP_SELF _tabs)"
  switch="$refresh+first"
  label='transform-preview-label:f={1}; n=${f##*/}; echo " ${f%/*}/${n%.*} "'

  # Top to bottom: category tabs, list, search input, key hints
  choice="$(fzf_ui --delimiter='\t' --with-nth=2.. --freeze-left=2 --tabstop=1 --info=inline-right \
    --list-label=' FuzzyPaste ' --input-label=' search ' --footer-label=' categories ' \
    --footer="$(tabs)" --header='↵ copy  ·  tab / shift-tab switch category  ·  ^E edit  ·  ^X delete  ·  esc quit' \
    --preview="$FZP_SELF _preview {1} {q}" \
    --bind "focus:$label" --bind "result:$label" --bind 'change:refresh-preview' \
    --bind "tab:execute-silent($FZP_SELF _cycle 1)+$switch" \
    --bind "shift-tab:execute-silent($FZP_SELF _cycle -1)+$switch" \
    --bind "ctrl-e:execute($FZP_SELF _edit {1})+$refresh+refresh-preview" \
    --bind "ctrl-x:execute($FZP_SELF _delete {1})+$refresh" \
    <<<"$entries")" || status=$?
  case "$status" in
    0) ;;
    # Nothing matched, or Esc / Ctrl-C
    1 | 130) exit 0 ;;
    *) echo "fzp: fzf failed (status $status)." >&2; exit "$status" ;;
  esac

  file="${choice%%$'\t'*}"
  copy_template "$file"
  echo "Copied '${file%/*}/$(template_name "$file")' to the clipboard."
}
