# Shared by every fzp command and by the installer: where things are installed, the settings, prompts, the
# templates folder, the fzf look, full-screen handling and the preview. Sourced, not run on its own.

# Where the installer puts fzp, for this user
install_bin="$HOME/.local/bin/fzp"
install_lib="$HOME/.local/lib/fzp"
install_completion="${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion/completions/fzp"
bashrc_file="$HOME/.bashrc"
# The line above the PATH line the installer adds to ~/.bashrc, so it can be found and removed again
bashrc_marker='# Added by the fzp installer'
default_templates_dir="${XDG_DATA_HOME:-$HOME/.local/share}/fzp"

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  printf '%s' "${s%"${s##*[![:space:]]}"}"
}

# A done step, and a warning
ok_line() { printf '\e[32m ✓\e[0m %s\n' "$*"; }
warn_line() { printf '\e[33m ⚠\e[0m %s\n' "$*"; }

# "1 template", "3 templates"
plural() { if (( $1 == 1 )); then echo "1 $2"; else echo "$1 $2s"; fi; }

# The home folder is shown as "~"
shorten_home() {
  if [[ "$1" == "$HOME" || "$1" == "$HOME/"* ]]; then printf '~%s' "${1#"$HOME"}"; else printf '%s' "$1"; fi
}

# A folder as fzp keeps it: "~" means the home folder, a relative path starts from the home folder (not from
# wherever fzp is run), and "..", "//" and a trailing "/" are tidied up. Symlinks are kept as they are.
normalize_dir() {
  local dir="$1"
  if [[ "$dir" == "~" || "$dir" == "~/"* ]]; then
    dir="$HOME${dir:1}"
  elif [[ "$dir" != /* ]]; then
    dir="$HOME/$dir"
  fi
  realpath -ms -- "$dir"
}

# Reads the config file: "key = value" lines, read as text and never run. Sets config_file, templates_dir
# (the default when the file doesn't set it) and config_problems, the messages about lines fzp can't use.
load_config() {
  local line key value n=0 where
  config_file="${XDG_CONFIG_HOME:-$HOME/.config}/fzp/config"
  templates_dir="$default_templates_dir"
  fzp_editor=""
  config_problems=()
  [[ -f "$config_file" ]] || return 0
  where="$(shorten_home "$config_file")"
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    line="$(trim "$line")"
    [[ -z "$line" || "$line" == '#'* ]] && continue
    key="$(trim "${line%%=*}")"
    value=""
    [[ "$line" == *=* ]] && value="$(trim "${line#*=}")"
    case "$key" in
      templates_dir)
        if [[ -n "$value" ]]; then
          templates_dir="$(normalize_dir "$value")"
        else
          config_problems+=("\"templates_dir\" is empty in $where (line $n), so the default folder is used")
        fi ;;
      editor) fzp_editor="$value" ;;
      *) config_problems+=("ignoring unknown setting \"$key\" in $where (line $n)") ;;
    esac
  done <"$config_file"
}

# Points out config lines fzp can't use, so a typo doesn't go unnoticed
warn_config() {
  local problem
  for problem in "${config_problems[@]}"; do
    echo "fzp: $problem" >&2
  done
}

# Writes the config file (load_config sets where) with $1 as the templates folder
write_config() {
  local new=n
  [[ -f "$config_file" ]] || new=y
  mkdir -p "$(dirname "$config_file")"
  printf '%s\n' '# FuzzyPaste settings: one "key = value" per line, no quotes needed.' '' \
    '# Folder holding the templates; each subfolder is a category' \
    "templates_dir = $(shorten_home "$1")" >"$config_file"
  printf '%s\n' '' '# Editor for ctrl-e and "fzp add" (default: $VISUAL, then $EDITOR)' >>"$config_file"
  if [[ -n "$fzp_editor" ]]; then
    echo "editor = $fzp_editor" >>"$config_file"
  else
    echo '# editor = code --wait' >>"$config_file"
    # A first config file shows a terminal editor too
    [[ "$new" == n ]] || echo '# editor = nano' >>"$config_file"
  fi
}

# Yes/no question; $2 is the answer Enter gives (y or n). Returns 0 for yes, 1 for no and 2 when the user
# presses Ctrl-D. Without a terminal it takes the default answer, and shows it.
ask() {
  local answer hint="[Y/n]"
  [[ "$2" == n ]] && hint="[y/N]"
  if [[ ! -t 0 ]]; then
    printf ' %s %s %s\n' "$1" "$hint" "$2"
    [[ "$2" == y ]]
    return
  fi
  read -r -p " $1 $hint " answer || { echo; return 2; }
  [[ "${answer:-$2}" == [yY]* ]]
}

# Asks for the templates folder, prefilled with $1, and sets answer_dir to it (as normalize_dir keeps it).
# Fails when the user presses Ctrl-D. Without a terminal it takes $1.
ask_folder() {
  local dir=""
  if [[ ! -t 0 ]]; then
    answer_dir="$(normalize_dir "$1")"
    printf ' Templates folder: %s\n' "$(shorten_home "$answer_dir")"
    return 0
  fi
  while [[ -z "$dir" ]]; do
    read -r -e -i "$(shorten_home "$1")" \
      -p $'\001\e[1;36m\002 Templates folder:\001\e[0m\002 ' dir || { echo; return 1; }
    dir="$(trim "$dir")"
  done
  answer_dir="$(normalize_dir "$dir")"
}

# Number of templates in the templates folder $1
count_templates() {
  [[ -d "$1" ]] || { echo 0; return; }
  # From inside the folder, so hidden folders in its own path (~/.local) don't count as hidden
  (cd "$1" && template_files | wc -l)
}

# Moves into the templates folder, or explains how to set one up
enter_templates_dir() {
  if [[ ! -d "$templates_dir" ]]; then
    echo "fzp: the templates folder $(shorten_home "$templates_dir") doesn't exist. Create it, or choose another one with \"fzp config\"." >&2
    exit 1
  fi
  cd "$templates_dir"
}

# Each folder in the templates folder is a category, except hidden ones and "all", which is the name of the
# tab with every template
categories() {
  find . -mindepth 1 -maxdepth 1 -type d -not -name '.*' -not -name all -printf '%P\n' | sort
}

# Every template, as <category>/<file>, relative to the templates folder: the non-empty text files right inside
# a category folder, with any extension. Hidden files are skipped, and so are binary ones (grep -I, in the C
# locale so text in another encoding isn't taken for binary).
template_files() {
  find . -mindepth 2 -maxdepth 2 -type f -not -name '.*' -not -path './.*' -not -path './all/*' -print0 |
    { LC_ALL=C xargs -0 -r grep -lIZ '' -- || true; } | tr '\0' '\n' | sed 's|^\./||' | sort
}

# A template's name: its file name without the folder and the extension. Sets REPLY (no subshell, for the
# loops that name every template), or prints it when called as template_name.
name_of() {
  REPLY="${1##*/}"
  REPLY="${REPLY%.*}"
}
template_name() {
  name_of "$1"
  printf '%s' "$REPLY"
}

# A leading "#", "##"... and the spaces after it aren't part of a description
strip_hashes() { sed 's/^#\+ *//'; }

# How a one-line comment looks in file $1, going by its extension ("#" when it has none or it isn't listed).
# Sets mark_open and mark_close (empty unless the comment has to be closed).
comment_marks() {
  local ext=""
  [[ "${1##*/}" == *.* ]] && ext="${1##*.}"
  mark_close=""
  case "${ext,,}" in
    sql | lua | hs) mark_open="--" ;;
    js | jsx | ts | tsx | c | h | cpp | hpp | cs | java | go | rs | kt | swift | php | scss) mark_open="//" ;;
    html | htm | xml | svg) mark_open="<!--" mark_close="-->" ;;
    css) mark_open="/*" mark_close="*/" ;;
    ini | el | lisp | clj) mark_open=";" ;;
    *) mark_open="#" ;;
  esac
}

# A template's description: its first line, without a Windows line ending or the comment marks of its file
# type (leading "#"s are dropped in any file).
# description_of sets REPLY, with no process started (list reads one per template).
description_of() {
  REPLY=""
  IFS= read -r REPLY <"$1" || [[ -n "$REPLY" ]] || true
  REPLY="${REPLY%$'\r'}"
  local mark_open mark_close
  comment_marks "$1"
  [[ "$REPLY" == "$mark_open"* ]] || mark_open="#" mark_close=""
  [[ "$REPLY" == "$mark_open"* ]] || return 0
  while [[ "$REPLY" == "$mark_open"* ]]; do REPLY="${REPLY#"$mark_open"}"; done
  REPLY="${REPLY#"${REPLY%%[! ]*}"}"
  [[ -n "$mark_close" && "$REPLY" == *"$mark_close" ]] || return 0
  REPLY="${REPLY%"$mark_close"}"
  REPLY="${REPLY%"${REPLY##*[! ]}"}"
}
template_description() {
  description_of "$1"
  printf '%s\n' "$REPLY"
}

# A template's body, the part fzp copies: everything after the description line and the blank lines right
# after it, byte for byte (a line holding only a Windows line ending counts as blank)
template_body() { tail -n +2 "$1" | sed $'/[^\r]/,$!d'; }

# The editor to open templates with: the "editor" setting of the config file, else VISUAL, else EDITOR (it
# may carry options, like "code --wait"). Prints it; fails when none is set or its command isn't installed.
editor_command() {
  local editor="${fzp_editor:-${VISUAL:-${EDITOR:-}}}"
  printf '%s' "$editor"
  [[ -n "$editor" ]] && command -v "${editor%% *}" >/dev/null
}

# What to tell the user when editor_command $1 failed
editor_problem() {
  if [[ -z "$1" ]]; then
    echo 'No editor is set. Add "editor = ..." to the fzp config, or set VISUAL or EDITOR.'
  else
    echo "The editor \"$1\" wasn't found. Fix \"editor\" in the fzp config, VISUAL or EDITOR."
  fi
}

# For fzp add, which mixes fzf screens with plain terminal prompts: take over the whole terminal
# like vim does for all its steps, and give the previous contents back on exit. (fzf does this by
# itself for the picker; --height=100% would too, but switches back after each step.)
# Anything printed for the user afterwards must come after leave_screen.
in_screen=0
enter_screen() {
  [[ -t 1 ]] || return 0
  tput smcup
  clear
  in_screen=1
}
leave_screen() {
  (( in_screen )) || return 0
  tput rmcup
  in_screen=0
}

# fzp needs fzf 0.74 or newer. Returns 0 when the fzf at $1 accepts every option and action fzp uses
# (an older one exits with status 2); otherwise prints fzf's complaint and fails.
fzf_check() {
  local status=0 error
  error="$("$1" --filter=x --style=full --footer=x --footer-label=x --freeze-left=1 --gutter=x \
    --ghost=x --no-input --list-label=x --input-label=x --header-first --info=inline-right \
    --tabstop=1 --no-clear --layout=reverse-list --with-shell=x \
    --bind 'tab:transform-footer(echo),alt-enter:print-query,change:refresh-preview' \
    --bind 'start,resize:transform-footer(echo),click-footer:bg-transform(echo),alt-w:reload(true)+wait+pos(1)' \
    </dev/null 2>&1 >/dev/null)" || status=$?
  (( status <= 1 )) && return 0
  printf '%s\n' "${error:-$1 exited with status $status}"
  return 1
}

# How much of the width the preview takes (the category footer gets what's left, see footer_width)
preview_percent=55

# The fzf look every command shares; callers add their own labels, keys and preview. fzf runs the
# callbacks with bash, whatever the user's shell is.
fzf_ui() {
  "$fzp_fzf" --with-shell 'bash -c' --ansi --style=full --layout=reverse-list --header-first \
    --pointer='▌' --gutter=' ' --prompt='› ' --preview-window="right,$preview_percent%,noinfo" \
    --color='label:bold:cyan,pointer:cyan,hl:magenta:underline,hl+:bold:magenta:underline,ghost:dim' \
    "$@"
}

# The preview needs GNU awk (case-insensitive matching, accented letters counted as one); some
# systems install it as gawk next to a different default awk
fzp_awk="${FZP_AWK:-$(command -v gawk || echo awk)}"

# The preview, in one awk pass (it runs on every cursor move, so each extra process is felt): a blank top
# margin, the description (the first line, as description_of reads it) in bold cyan, a
# blank line, then the body (see template_body), all wrapped at spaces to the preview width keeping each
# line's indentation. Every case-insensitive occurrence of the words of the fzf query ($2, optional) is
# marked in bold underlined magenta; negated (!word) and | terms are skipped.
render_preview() {
  local width=$(( ${FZF_PREVIEW_COLUMNS:-80} - 1 )) mark_open mark_close
  comment_marks "$1"
  # The query goes through the environment, as awk -v would treat backslashes in it as escapes
  q="${2:-}" "$fzp_awk" -v w="$width" -v mo="$mark_open" -v mc="$mark_close" '
    function hl(s, base,   out) {
      if (re == "") return s
      out = ""
      while (match(s, re)) {
        out = out substr(s, 1, RSTART - 1) "\033[1;4;35m" substr(s, RSTART, RLENGTH) "\033[0m" base
        s = substr(s, RSTART + RLENGTH)
      }
      return out s
    }
    function emit(s, desc) {
      if (desc) print "\033[1;36m" hl(s, "\033[1;36m") "\033[0m"
      else print hl(s, "")
    }
    function wrap(s, desc,   indent, n, words, room, line, i) {
      if (length(s) <= w) { emit(s, desc); return }
      match(s, /^[ \t]*/); indent = substr(s, 1, RLENGTH); line = indent
      n = split(substr(s, RLENGTH + 1), words, " ")
      room = w - length(indent); if (room < 10) room = 10
      for (i = 1; i <= n; i++) {
        if (line != indent && length(line) + 1 + length(words[i]) > w) { emit(line, desc); line = indent }
        while (length(words[i]) > room) { emit(indent substr(words[i], 1, room), desc); words[i] = substr(words[i], room + 1) }
        line = line (line == indent ? "" : " ") words[i]
      }
      emit(line, desc)
    }
    BEGIN {
      IGNORECASE = 1
      n = split(ENVIRON["q"], terms, " ")
      for (i = 1; i <= n; i++) {
        t = terms[i]
        if (t ~ /^!/ || t == "|") continue
        sub(/^\x27/, "", t); sub(/^\^/, "", t); sub(/\$$/, "", t)
        if (t == "") continue
        gsub(/[][\\.^$*+?(){}|\/]/, "\\\\&", t)
        re = re (re == "" ? "" : "|") t
      }
      print ""
    }
    NR == 1 {
      s = $0; sub(/\r$/, "", s)
      m = mo; c = mc
      if (index(s, m) != 1) { m = "#"; c = "" }
      if (index(s, m) == 1) {
        while (index(s, m) == 1) s = substr(s, length(m) + 1)
        sub(/^ +/, "", s)
        if (c != "" && length(s) >= length(c) && substr(s, length(s) - length(c) + 1) == c) {
          s = substr(s, 1, length(s) - length(c)); sub(/ +$/, "", s)
        }
      }
      wrap(s, 1); next
    }
    NR == 2 { print "" }
    { if (!body) { if ($0 !~ /[^\r]/) next; body = 1 }; wrap($0, 0) }
    END { if (NR < 2) print "" }
  ' "$1"
}
