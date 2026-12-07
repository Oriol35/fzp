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

# Columns the category footer has: what the preview leaves, minus the borders and padding around it (measured
# with fzf's --style=full). fzf tells its callbacks its width in FZF_COLUMNS.
footer_width() {
  local cols="${FZF_COLUMNS:-$(tput cols 2>/dev/null || echo 80)}" width
  width=$(( cols - cols * preview_percent / 100 - 6 ))
  (( width < 1 )) && width=1
  echo "$width"
}

# Where each category tab goes in a footer $1 columns wide. A tab is " name ", with two spaces before the next
# one; a tab that would go past the edge starts a new line (unless it's the first on its line). Sets tab_names,
# tab_lines and tab_cols (the tab's first column), counting from 1. tabs draws this layout and tab_at reads
# clicks with it.
tab_layout() {
  local c line=1 col=1 end
  mapfile -t tab_names < <(echo all; categories)
  tab_lines=() tab_cols=()
  for c in "${tab_names[@]}"; do
    end=$(( col + ${#c} + 1 ))
    if (( col > 1 && end > $1 )); then
      line=$(( line + 1 )) col=1 end=$(( ${#c} + 2 ))
    fi
    tab_lines+=("$line") tab_cols+=("$col")
    col=$(( end + 3 ))
  done
}

# The category whose tab is at line $1, column $2 of the footer (a click), or fails on blank space
tab_at() {
  local i tab_names tab_lines tab_cols
  tab_layout "$(footer_width)"
  for i in "${!tab_names[@]}"; do
    if (( tab_lines[i] == $1 && $2 >= tab_cols[i] && $2 <= tab_cols[i] + ${#tab_names[i]} + 1 )); then
      printf '%s\n' "${tab_names[i]}"
      return 0
    fi
  done
  return 1
}

# Category tabs, with the active one highlighted, wrapped to the footer's width. An empty category being deleted
# has its tab in red, on a red background for a moment after a wrong name.
tabs() {
  local active i out="" tab_names tab_lines tab_cols state_mode state_file active_colour=$'\e[1;30;46m'
  active="$(active_tab)"
  read_state
  if [[ "$state_mode" == delete && -d "$state_file" && "$state_file" == "$active" ]]; then
    active_colour=$'\e[1;31m'
    [[ -f "$FZP_STATE.error" ]] && active_colour=$'\e[1;97;41m'
  fi
  tab_layout "$(footer_width)"
  for i in "${!tab_names[@]}"; do
    if (( i > 0 )); then
      if (( tab_lines[i] > tab_lines[i - 1] )); then out+=$'\n'; else out+='  '; fi
    fi
    if [[ "${tab_names[i]}" == "$active" ]]; then
      out+="$active_colour ${tab_names[i]} "$'\e[0m'
    else
      out+=$'\e[2m '"${tab_names[i]}"$' \e[0m'
    fi
  done
  printf '%s\n' "$out"
}

# One row per template in the active tab: <path> TAB <category> TAB <name> TAB <description>.
# Category and name stay frozen while the description scrolls to the match. Names are padded
# with U+2800 (braille blank) because fzf trims trailing spaces in frozen fields.
# One row can be painted, going by the picker's state (see manage.sh): the template being deleted has its
# category and name in red, and its name on a red background for a moment after a wrong name; the one just
# copied with -k is green.
list() {
  local active f files=() names=() name width=0 cat_width=0 pad category i state_mode state_file
  local paint_file="" paint_cat=$'\e[36m' paint_name="" paint_desc=$'\e[2m' cat_colour
  active="$(active_tab)"
  read_state
  if [[ "$state_mode" == delete ]]; then
    paint_file="$state_file" paint_cat=$'\e[31m' paint_name=$'\e[1;31m'
    [[ -f "$FZP_STATE.error" ]] && paint_name=$'\e[1;97;41m'
  elif [[ -f "${FZP_STATE:-}.copied" ]]; then
    paint_file="$(<"$FZP_STATE.copied")" paint_cat=$'\e[32m' paint_name=$'\e[1;32m' paint_desc=$'\e[32m'
  fi
  while IFS= read -r f; do
    [[ "$active" == all || "$f" == "$active/"* ]] || continue
    files+=("$f")
    name_of "$f"
    names+=("$REPLY")
    (( ${#REPLY} > width )) && width=${#REPLY}
    category="${f%%/*}"
    (( ${#category} > cat_width )) && cat_width=${#category}
  done < <(template_files)
  for i in "${!files[@]}"; do
    f="${files[i]}" name="${names[i]}"
    printf -v pad '%*s' $(( width + 2 - ${#name} )) ''
    pad="${pad// /$'\xe2\xa0\x80'}"
    category="" cat_colour=$'\e[36m'
    [[ "$f" == "$paint_file" ]] && cat_colour="$paint_cat"
    [[ "$active" == all ]] && printf -v category '%s%-*s\e[0m' "$cat_colour" $(( cat_width + 2 )) "${f%%/*}"
    description_of "$f"
    if [[ "$f" != "$paint_file" ]]; then
      printf '%s\t%s\t%s%s\t\e[2m%s\e[0m\n' "$f" "$category" "$name" "$pad" "$REPLY"
    else
      printf '%s\t%s\t%s%s\e[0m%s\t%s%s\e[0m\n' "$f" "$category" "$paint_name" "$name" "$pad" "$paint_desc" "$REPLY"
    fi
  done
}

# Which row of the active tab's list (counting from 1) template $1 is on, as list orders them
row_of() {
  local active f n=0
  active="$(active_tab)"
  while IFS= read -r f; do
    [[ "$active" == all || "$f" == "$active/"* ]] || continue
    n=$((n + 1))
    [[ "$f" == "$1" ]] && { echo "$n"; return 0; }
  done < <(template_files)
  return 1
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
  local entries key keys=() label choice file status=0 fzp_tmp keep_reset=""
  enter_templates_dir
  export FZP_TAB FZP_STATE
  # One private folder (mode 700) for the files fzf's callbacks share, so nobody else can plant a link where
  # one of them is written
  fzp_tmp="$(mktemp -d)"
  FZP_TAB="$fzp_tmp/tab"
  FZP_STATE="$fzp_tmp/state"
  trap "rm -rf '$fzp_tmp'" EXIT
  echo all >"$FZP_TAB"
  echo search >"$FZP_STATE"

  entries="$(list)"
  [[ -n "$entries" ]] || { echo "fzp: no templates in $(shorten_home "$templates_dir") yet. \"fzp add\" saves one." >&2; exit 1; }

  # These keys mean different things while a delete is being confirmed, so fzp _key decides what they do
  for key in enter esc tab btab ctrl-e ctrl-x click-footer; do
    keys+=(--bind "$key:transform($FZP_SELF _key $key {1} {q})")
  done
  # With -k the header says what was copied (like the wrong-name message), until the cursor moves or the
  # query changes; fzp _key then puts the hints back
  [[ -n "${FZP_KEEP:-}" ]] && keep_reset="transform([[ ! -e \"\$FZP_STATE.copied\" ]] || $FZP_SELF _key focus {1} {q})+"
  # keep_reset goes before $label, whose "action:argument" form takes everything after it
  label='transform-preview-label:f={1}; n=${f##*/}; echo " ${f%/*}/${n%.*} "'

  # Top to bottom: category tabs, list, search input, key hints
  choice="$(fzf_ui --delimiter='\t' --with-nth=2.. --freeze-left=2 --tabstop=1 --info=inline-right \
    --list-label=' FuzzyPaste ' --input-label=' search ' --footer-label=' categories ' \
    --footer="$(tabs)" --header="$(picker_hints)" \
    --preview="$FZP_SELF _preview {1} {q}" \
    --bind "focus:$keep_reset$label" --bind "result:$label" \
    --bind "start,resize:$(fzf_action transform-footer "$FZP_SELF _tabs")" \
    --bind "change:refresh-preview+${keep_reset}transform([[ ! -e \"\$FZP_STATE.error\" ]] || $FZP_SELF _key change {1} {q})" \
    "${keys[@]}" \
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
