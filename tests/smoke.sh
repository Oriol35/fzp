#!/usr/bin/env bash
# fzp's tests: plain bash, no framework. Each test_* function runs in its own subshell, with a throwaway
# HOME, stand-in fzf and clipboard tools on PATH, and none of your own settings.
#   tests/smoke.sh            run every test
#   tests/smoke.sh PATTERN    run the tests whose name matches PATTERN (an extended regex)
# The tests that download from the internet only run with FZP_TEST_NETWORK=1.
set -uo pipefail

root="$(cd "$(dirname "$(realpath "$0")")/.." && pwd)"

# ---------------------------------------------------------------------------------------------------------------
# Helpers

flunk() { printf '    %s\n' "$@" >&2; return 1; }
assert_eq() { [[ "$1" == "$2" ]] || flunk "${3:-value}: expected [$1]" "got      [$2]"; }
assert_contains() { [[ "$1" == *"$2"* ]] || flunk "expected to find [$2] in:" "$1"; }
assert_not_contains() { [[ "$1" != *"$2"* ]] || flunk "expected not to find [$2] in:" "$1"; }
assert_file() { [[ -e "$1" || -L "$1" ]] || flunk "missing: $1"; }
assert_no_file() { [[ ! -e "$1" && ! -L "$1" ]] || flunk "should not exist: $1"; }
# Ends the current test as skipped
skip_test() { echo "$1"; exit 200; }

# A stand-in command $1 in the sandbox's stubs folder, running the bash code $2
stub() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$HOME/stubs/$1"
  chmod +x "$HOME/stubs/$1"
}
# An fzf too old for fzp: rejects the options fzp uses, the way an old fzf does
stub_old_fzf() { stub fzf 'echo "unknown option: --freeze-left" >&2; exit 2'; }

# A throwaway HOME with stand-ins: fzf accepts everything, and the clipboard tools use the file ~/clipboard
sandbox() {
  HOME="$(mktemp -d "$tmp_root/home.XXXX")"
  export HOME
  unset XDG_CONFIG_HOME XDG_DATA_HOME WSL_DISTRO_NAME WAYLAND_DISPLAY DISPLAY VISUAL EDITOR FZP_CONFIG \
    FZP_TEMPLATES_DIR
  mkdir -p "$HOME/stubs"
  stub fzf 'if [[ "${1:-}" == --version ]]; then echo "0.74.5 (stub)"; fi'
  stub wl-copy 'cat >"$HOME/clipboard"'
  stub clip.exe 'cat >"$HOME/clipboard"'
  stub wl-paste 'cat "$HOME/clipboard"'
  export PATH="$HOME/stubs:/usr/local/bin:/usr/bin:/bin"
  cd "$HOME"
}

# Loads fzp's functions into the test, as bin/fzp would, without WSL detection or Windows programs from
# this machine
load_fzp() {
  FZP_LIB="$root/lib/fzp"
  FZP_SELF="$root/bin/fzp"
  local f
  for f in "$root"/lib/fzp/*.sh; do source "$f"; done
  fzp_wsl_interop=/nonexistent
  fzp_windows_system32=/nonexistent
}

# ---------------------------------------------------------------------------------------------------------------
# Commands

test_help_runs() {
  local out
  out="$("$root/bin/fzp" help)"
  assert_contains "$out" "fzp add"
}

test_version() {
  assert_eq "fzp 0.3.0" "$("$root/bin/fzp" --version)"
  assert_eq "fzp 0.3.0" "$("$root/bin/fzp" -V)"
}

test_help_shows_folders() {
  write_raw_config 'templates_dir = ~/t'
  mkdir -p "$HOME/t/a" && printf '# x\ny\n' >"$HOME/t/a/x.md"
  local out
  out="$("$root/bin/fzp" --help)"
  assert_contains "$out" "fzp uninstall"
  assert_contains "$out" "Config file:      ~/.config/fzp/config"$'\n'
  assert_contains "$out" "Templates folder: ~/t (1 template)"
}

test_help_without_config() {
  local out
  out="$("$root/bin/fzp" -h)"
  assert_contains "$out" "~/.config/fzp/config (not created yet)"
  assert_contains "$out" "Templates folder: ~/.local/share/fzp (doesn't exist yet)"
}

test_missing_templates_folder_message() {
  write_raw_config 'templates_dir = ~/gone'
  local out status=0
  out="$("$root/bin/fzp" 2>&1)" || status=$?
  assert_eq 1 "$status" status
  assert_contains "$out" "the templates folder ~/gone doesn't exist"
  assert_contains "$out" '"fzp config"'
}

test_unknown_command() {
  local status=0
  "$root/bin/fzp" nope 2>/dev/null || status=$?
  assert_eq 1 "$status"
}

test_completion() {
  source "$root/share/bash-completion/completions/fzp"
  COMP_WORDS=(fzp un) COMP_CWORD=1
  _fzp
  assert_eq uninstall "${COMPREPLY[*]}"
  COMP_WORDS=(fzp -) COMP_CWORD=1
  _fzp
  assert_eq "-k -h --help -V --version" "${COMPREPLY[*]}"
}

# ---------------------------------------------------------------------------------------------------------------
# Config

# Writes the config file, one argument per line
write_raw_config() {
  mkdir -p "$HOME/.config/fzp"
  printf '%s\n' "$@" >"$HOME/.config/fzp/config"
}

test_config_default() {
  load_fzp
  load_config
  assert_eq "$HOME/.local/share/fzp" "$templates_dir" templates_dir
  assert_eq 0 "${#config_problems[@]}" problems
}

test_config_reads_templates_dir() {
  write_raw_config '# comment' '' 'templates_dir = ~/My Templates/'
  load_fzp
  load_config
  assert_eq "$HOME/My Templates" "$templates_dir"
  assert_eq 0 "${#config_problems[@]}" problems
}

test_config_relative_is_from_home() {
  write_raw_config 'templates_dir = notes'
  load_fzp
  cd /tmp
  load_config
  assert_eq "$HOME/notes" "$templates_dir"
}

test_config_ignores_env() {
  mkdir -p "$HOME/other"
  printf 'templates_dir = /tmp/elsewhere\n' >"$HOME/other/config"
  export FZP_TEMPLATES_DIR=/tmp/x FZP_CONFIG="$HOME/other/config"
  load_fzp
  load_config
  assert_eq "$HOME/.local/share/fzp" "$templates_dir"
  assert_eq "$HOME/.config/fzp/config" "$config_file"
}

test_config_problems() {
  write_raw_config 'colour = red' 'templates_dir ='
  load_fzp
  load_config
  assert_eq 2 "${#config_problems[@]}" problems
  assert_contains "${config_problems[0]}" '"colour"'
  assert_contains "${config_problems[0]}" '.config/fzp/config'
  assert_contains "${config_problems[1]}" 'templates_dir'
  assert_contains "${config_problems[1]}" 'empty'
  assert_contains "${config_problems[1]}" '.config/fzp/config'
  assert_eq "$HOME/.local/share/fzp" "$templates_dir" "fallback"
}

test_write_config_roundtrip() {
  load_fzp
  load_config
  write_config "$HOME/a b"
  assert_contains "$(<"$HOME/.config/fzp/config")" 'templates_dir = ~/a b'
  load_config
  assert_eq "$HOME/a b" "$templates_dir"
  assert_eq 0 "${#config_problems[@]}" problems
}

test_write_config_nano_example_only_when_new() {
  load_fzp
  load_config
  write_config "$HOME/t"
  assert_contains "$(<"$config_file")" '# editor = nano'
  write_config "$HOME/u"
  assert_not_contains "$(<"$config_file")" '# editor = nano'
}

test_description_follows_the_file_type() {
  load_fzp
  local spec out
  for spec in 'a.md|# Hi there' 'a.sql|-- Hi there' 'a.JS|// Hi there' 'a.html|<!-- Hi there -->' \
    'a.css|/* Hi there */' 'a.ini|; Hi there' 'a.sql|# Hi there' 'noext|# Hi there' 'a.md|Hi there'; do
    printf '%s\r\n\nbody\n' "${spec#*|}" >"${spec%%|*}"
    assert_eq "Hi there" "$(template_description "${spec%%|*}")" "list: $spec"
    out="$(render_preview "${spec%%|*}" | sed -n 2p)"
    assert_eq $'\e[1;36mHi there\e[0m' "$out" "preview: $spec"
  done
  # A mark of another file type is part of the description
  printf -- '-- verbose\nbody\n' >a.sh
  assert_eq "-- verbose" "$(template_description a.sh)"
}

test_ask_default_without_terminal() {
  load_fzp
  local status=0
  ask "Q?" y </dev/null || status=$?
  assert_eq 0 "$status" "default yes"
  status=0
  ask "Q?" n </dev/null || status=$?
  assert_eq 1 "$status" "default no"
}

test_no_legacy_words() {
  local found
  found="$(grep -rnE 'FZP_CONFIG|FZP_TEMPLATES_DIR|old_settings|older fzp|"library"|"height"' "$root/bin" "$root/lib" || true)"
  assert_eq "" "$found"
}

# ---------------------------------------------------------------------------------------------------------------
# Templates

# A templates folder at ~/t with three real templates and everything that must not count as one
make_fixture() {
  mkdir -p "$HOME/t" && cd "$HOME/t"
  mkdir -p "My Prompts" cmds/deep .git all
  printf '# Traducció\n\nbody\n' >"My Prompts/traducció.md"
  printf '# X\necho x\n' >cmds/x.sh
  printf '# Title\r\nbody\r\n' >cmds/crlf.txt
  printf '# nested\n' >cmds/deep/nested.md
  printf '# hidden\n' >cmds/.hidden.md
  printf '# git\n' >.git/c.md
  printf '# all\n' >all/a.md
  printf '\x89PNG\x00\x01' >cmds/logo.png
  : >cmds/empty.txt
  printf '# top\n' >top.md
}

test_categories() {
  load_fzp
  make_fixture
  assert_eq "$(printf '%s\n' cmds "My Prompts" | sort)" "$(categories)"
}

test_template_files() {
  load_fzp
  make_fixture
  assert_eq "$(printf '%s\n' cmds/crlf.txt cmds/x.sh "My Prompts/traducció.md" | sort)" "$(template_files)"
}

test_template_files_empty_folder() {
  load_fzp
  mkdir -p "$HOME/empty/cat" && cd "$HOME/empty"
  assert_eq "" "$(template_files)"
}

test_count_templates() {
  load_fzp
  make_fixture
  cd /
  assert_eq 3 "$(count_templates "$HOME/t")"
  assert_eq 0 "$(count_templates "$HOME/missing")"
}

test_template_name() {
  load_fzp
  assert_eq "b.c" "$(template_name a/b.c.md)"
  assert_eq "Makefile" "$(template_name a/Makefile)"
  assert_eq "traducció" "$(template_name "My Prompts/traducció.md")"
}

test_template_description_crlf() {
  load_fzp
  make_fixture
  assert_eq "Title" "$(template_description cmds/crlf.txt)"
  assert_eq "Traducció" "$(template_description "My Prompts/traducció.md")"
}

# ---------------------------------------------------------------------------------------------------------------
# Clipboard

test_clipboard_linux_wayland() {
  export WAYLAND_DISPLAY=w
  load_fzp
  assert_eq wl-copy "$(clipboard_tool)"
  printf 'héllo\n\n' | copy_to_clipboard
  printf 'héllo\n\n' | cmp - "$HOME/clipboard"
}

test_clipboard_wsl_prefers_clip_exe() {
  export WSL_DISTRO_NAME=Test WAYLAND_DISPLAY=w
  load_fzp
  assert_eq clip.exe "$(clipboard_tool)"
  printf 'héllo\n' | copy_to_clipboard
  printf 'héllo\n' | iconv -f UTF-8 -t UTF-16LE | cmp - "$HOME/clipboard"
}

test_clipboard_wsl_paste() {
  export WSL_DISTRO_NAME=Test
  stub powershell.exe "printf 'a\r\nb\r\n'"
  load_fzp
  paste_from_clipboard >"$HOME/pasted"
  printf 'a\nb\n' | cmp - "$HOME/pasted"
}

test_clipboard_wsl_without_windows_path() {
  export WSL_DISTRO_NAME=Test
  load_fzp
  mkdir -p "$HOME/win"
  mv "$HOME/stubs/clip.exe" "$HOME/win/clip.exe"
  fzp_windows_system32="$HOME/win"
  assert_eq "$HOME/win/clip.exe" "$(clipboard_tool)"
  printf 'x' | copy_to_clipboard
  printf 'x' | iconv -f UTF-8 -t UTF-16LE | cmp - "$HOME/clipboard"
}

# xclip, and wl-copy before 2.1, leave a process running to serve the clipboard. If it keeps stdout, whoever
# reads fzp's output (fzf, with -k) waits for it and the picker freezes.
test_clipboard_tool_left_running_does_not_hold_output() {
  local t
  for t in wl-copy xclip xsel; do
    stub "$t" 'cat >/dev/null; sleep 5 &'
  done
  load_fzp
  for t in wl-copy xclip xsel; do
    clipboard_tool() { echo "$t"; }
    SECONDS=0
    printf x | copy_to_clipboard | cat
    (( SECONDS < 3 )) || flunk "$t: copying waited for the process it left running"
  done
}

test_clipboard_none() {
  rm "$HOME/stubs/wl-copy" "$HOME/stubs/clip.exe"
  export WAYLAND_DISPLAY=w WSL_DISTRO_NAME=Test PATH="$HOME/stubs"
  load_fzp
  local status=0 message
  clipboard_tool >/dev/null || status=$?
  assert_eq 1 "$status" "clipboard_tool status"
  message="$(echo x | copy_to_clipboard 2>&1)" && flunk "copy_to_clipboard should fail"
  assert_contains "$message" xsel
}

# ---------------------------------------------------------------------------------------------------------------
# Picker

# Copies the template made of the bytes $1 and compares the clipboard with the bytes $2
check_copy() {
  export WAYLAND_DISPLAY=w
  load_fzp
  printf "$1" >"$HOME/template.md"
  copy_template "$HOME/template.md"
  printf "$2" | cmp - "$HOME/clipboard"
}

test_copy_template_exact() { check_copy '# d\n\n\nbody\n\n\n' 'body\n\n\n'; }
test_copy_template_no_final_newline() { check_copy '# d\nlast' 'last'; }
test_copy_template_crlf() { check_copy '# d\r\n\r\nx\r\n' 'x\r\n'; }

test_tabs_with_spaces() {
  load_fzp
  mkdir -p "$HOME/t/My Prompts" "$HOME/t/cmds" && cd "$HOME/t"
  FZP_TAB="$HOME/tab"
  echo "My Prompts" >"$FZP_TAB"
  local out
  out="$(tabs)"
  assert_contains "$out" $'46m My Prompts \e[0m'
  assert_not_contains "$out" ' My '$'\e[0m'
}

test_footer_width() {
  load_fzp
  assert_eq 17 "$(FZF_COLUMNS=50 footer_width)"
  assert_eq 30 "$(FZF_COLUMNS=80 footer_width)"
  assert_eq 56 "$(FZF_COLUMNS=137 footer_width)"
  assert_eq 1 "$(FZF_COLUMNS=5 footer_width)"
}

test_tabs_wrap() {
  load_fzp
  mkdir -p "$HOME/t/prompts" "$HOME/t/commands" && cd "$HOME/t"
  FZP_TAB="$HOME/tab"; echo all >"$FZP_TAB"
  # width 17: " all " cols 1-5, " commands " 8-17 (fits exactly), " prompts " -> line 2
  assert_eq 2 "$(FZF_COLUMNS=50 tabs | wc -l)"
  assert_eq 1 "$(FZF_COLUMNS=200 tabs | wc -l)"
}

test_tabs_wrap_tiny() {
  load_fzp
  mkdir -p "$HOME/t/prompts" "$HOME/t/commands" && cd "$HOME/t"
  FZP_TAB="$HOME/tab"; echo all >"$FZP_TAB"
  assert_eq 3 "$(FZF_COLUMNS=5 tabs | wc -l)"
}

test_tabs_wrap_by_chars() {
  load_fzp
  export LC_ALL=C.UTF-8
  mkdir -p "$HOME/t/a b" "$HOME/t/zé" && cd "$HOME/t"
  FZP_TAB="$HOME/tab"; echo all >"$FZP_TAB"
  # " all " 1-5, " a b " 8-12, " zé " 15-18: fits in 18 only when é counts as one character
  tab_layout 18
  assert_eq "1 1 1" "${tab_lines[*]}"
  assert_eq "1 8 15" "${tab_cols[*]}"
}

test_cycle_with_spaces() {
  load_fzp
  mkdir -p "$HOME/t/a b" "$HOME/t/c" && cd "$HOME/t"
  FZP_TAB="$HOME/tab"
  echo all >"$FZP_TAB"
  cycle 1
  assert_eq "a b" "$(<"$FZP_TAB")"
  cycle 1
  assert_eq c "$(<"$FZP_TAB")"
  cycle 1
  assert_eq all "$(<"$FZP_TAB")"
  cycle -1
  assert_eq c "$(<"$FZP_TAB")"
}

test_fzf_check() {
  load_fzp
  fzf_check fzf
  stub_old_fzf
  local out status=0
  out="$(fzf_check fzf)" || status=$?
  assert_eq 1 "$status" status
  assert_contains "$out" freeze-left
}

test_fzf_missing_message() {
  rm "$HOME/stubs/fzf"
  # The system folders without any fzf in them, so the real one (which draws on the terminal) can't run
  local d f
  mkdir "$HOME/nofzf"
  for d in /usr/local/bin /usr/bin /bin; do
    for f in "$d"/*; do
      [[ "${f##*/}" == fzf || -e "$HOME/nofzf/${f##*/}" ]] || ln -s "$f" "$HOME/nofzf/"
    done
  done
  export PATH="$HOME/stubs:$HOME/nofzf"
  mkdir -p "$HOME/.local/share/fzp/a" && printf '# x\ny\n' >"$HOME/.local/share/fzp/a/x.md"
  local out status=0
  out="$("$root/bin/fzp" 2>&1)" || status=$?
  assert_eq 1 "$status" status
  assert_contains "$out" "Run the fzp installer again"
}

# ---------------------------------------------------------------------------------------------------------------
# fzp add

test_slugify() {
  load_fzp
  assert_eq traduccio-nandu "$(printf 'Traducció Ñandú' | slugify)"
  local out
  out="$(printf 'a\xffb' | slugify)"
  [[ -n "$out" ]] || flunk "slugify of invalid UTF-8 is empty"
}

test_resolve_category() {
  load_fzp
  mkdir -p "$HOME/t/My Prompts" && cd "$HOME/t"
  assert_eq "My Prompts" "$(resolve_category "My Prompts")"
  assert_eq new-stuff "$(resolve_category "New Stuff")"
  assert_eq "" "$(resolve_category '!!!')"
  assert_eq all "$(resolve_category all)" "slug of all (add rejects it)"
}

# split_file_name "$1" must give the name $2 and the extension $3
check_split() {
  split_file_name "$1"
  assert_eq "$2" "$split_name" "name of [$1]"
  assert_eq "$3" "$split_ext" "extension of [$1]"
}

test_split_file_name() {
  load_fzp
  check_split "Deploy Notes" deploy-notes md
  check_split backup.SH backup sh
  check_split v1.2.notes.txt v1-2-notes txt
  check_split name. name md
  check_split "" "" md
  check_split '!!!' "" md
  check_split .sh "" sh
}

test_name_taken() {
  load_fzp
  mkdir -p "$HOME/t/cmds" && cd "$HOME/t"
  printf '# x\n' >cmds/x.sh
  printf '# x.y\n' >cmds/x.y.md
  assert_eq cmds/x.sh "$(name_taken cmds x)"
  assert_eq cmds/x.y.md "$(name_taken cmds x.y)"
  name_taken cmds y && flunk "y isn't taken"
  return 0
}

# ---------------------------------------------------------------------------------------------------------------
# fzp config

# ~/old with three templates, a binary file and a loose file; "~/new space" already has a/two.md
make_move_fixture() {
  mkdir -p "$HOME/old/a" "$HOME/old/b" "$HOME/new space/a"
  printf '# one\n1\n' >"$HOME/old/a/one.md"
  printf '# two\n2\n' >"$HOME/old/a/two.md"
  printf '# three\n3\n' >"$HOME/old/b/three.txt"
  printf '# run\necho hi\n' >"$HOME/old/b/run.sh"
  printf '%%PDF\x00' >"$HOME/old/a/notes.pdf"
  printf 'loose\n' >"$HOME/old/README"
  printf '# two, already here\n' >"$HOME/new space/a/two.md"
}

test_left_behind() {
  load_fzp
  make_move_fixture
  assert_eq "$(printf '%s\n' README a/notes.pdf a/two.md | sort)" \
    "$(templates_left_behind "$HOME/old" "$HOME/new space")"
}

test_move_templates() {
  load_fzp
  make_move_fixture
  move_templates "$HOME/old" "$HOME/new space" >/dev/null
  assert_file "$HOME/new space/a/one.md"
  assert_file "$HOME/new space/b/three.txt"
  assert_file "$HOME/new space/b/run.sh"
  assert_eq "# two, already here" "$(head -n1 "$HOME/new space/a/two.md")" "kept the new folder's two.md"
  assert_file "$HOME/old/a/two.md"
  assert_file "$HOME/old/README"
  assert_no_file "$HOME/old/b"
}

test_move_everything_removes_old() {
  load_fzp
  mkdir -p "$HOME/old/a"
  printf '# one\n1\n' >"$HOME/old/a/one.md"
  move_templates "$HOME/old" "$HOME/new" >/dev/null
  assert_file "$HOME/new/a/one.md"
  assert_no_file "$HOME/old"
  assert_eq "" "$(templates_left_behind "$HOME/new" "$HOME/other")" "nothing would stay behind"
}

test_same_or_nested_folders() {
  load_fzp
  mkdir -p "$HOME/real/a" "$HOME/other"
  ln -s "$HOME/real" "$HOME/link"
  same_or_nested "$HOME/real" "$HOME/link" || flunk "a symlink to the same folder"
  same_or_nested "$HOME/real" "$HOME/real/a" || flunk "a folder inside the other"
  same_or_nested "$HOME/link/a" "$HOME/real" || flunk "inside the other through a symlink"
  if same_or_nested "$HOME/real" "$HOME/other"; then flunk "different folders"; fi
  if same_or_nested "$HOME/real" "$HOME/not-yet"; then flunk "a new folder that doesn't exist yet"; fi
}

test_config_without_terminal() {
  local out status=0
  out="$("$root/bin/fzp" config </dev/null 2>&1)" || status=$?
  assert_eq 1 "$status" "status without a config file"
  assert_contains "$out" 'Run "fzp config" in a terminal'
  write_raw_config 'templates_dir = ~/t'
  out="$("$root/bin/fzp" config </dev/null)"
  assert_eq "$HOME/.config/fzp/config" "$out"
}

# ---------------------------------------------------------------------------------------------------------------
# fzp uninstall

# What an install leaves in ~: fzp, its code, a private fzf, completion, the PATH line, config and templates
make_fake_install() {
  mkdir -p "$HOME/.local/bin" "$HOME/.local/lib/fzp" "$HOME/.local/share/bash-completion/completions"
  cp "$root/bin/fzp" "$HOME/.local/bin/fzp"
  cp "$root"/lib/fzp/*.sh "$HOME/.local/lib/fzp/"
  printf '#!/bin/sh\n' >"$HOME/.local/lib/fzp/fzf"
  cp "$root/share/bash-completion/completions/fzp" "$HOME/.local/share/bash-completion/completions/fzp"
  printf '%s\n' 'export A=1' '# Added by the fzp installer' 'export PATH="$HOME/.local/bin:$PATH"' 'export B=2' \
    >"${1:-$HOME/.bashrc}"
  write_raw_config 'templates_dir = ~/t'
  mkdir -p "$HOME/t/a" && printf '# x\ny\n' >"$HOME/t/a/x.md"
}

test_uninstall_defaults() {
  make_fake_install
  local out
  out="$("$root/bin/fzp" uninstall </dev/null)"
  assert_no_file "$HOME/.local/bin/fzp"
  assert_no_file "$HOME/.local/lib/fzp"
  assert_no_file "$HOME/.local/lib"
  assert_no_file "$HOME/.local/share/bash-completion"
  assert_file "$HOME/.local/bin"
  assert_eq $'export A=1\nexport B=2' "$(<"$HOME/.bashrc")" ".bashrc"
  assert_file "$HOME/.bashrc.fzp-backup"
  assert_file "$HOME/.config/fzp/config"
  assert_file "$HOME/t/a/x.md"
  assert_contains "$out" "~/.config/fzp/config"
  assert_contains "$out" "~/t (1 template)"
}

test_uninstall_bashrc_symlink() {
  mkdir -p "$HOME/dotfiles"
  make_fake_install "$HOME/dotfiles/bashrc"
  ln -s "$HOME/dotfiles/bashrc" "$HOME/.bashrc"
  "$root/bin/fzp" uninstall </dev/null >/dev/null
  [[ -L "$HOME/.bashrc" ]] || flunk ".bashrc isn't a symlink any more"
  assert_eq $'export A=1\nexport B=2' "$(<"$HOME/dotfiles/bashrc")" "dotfiles/bashrc"
}

test_uninstall_leaves_other_fzp() {
  mkdir -p "$HOME/.local/bin"
  printf '#!/bin/sh\necho another tool\n' >"$HOME/.local/bin/fzp"
  "$root/bin/fzp" uninstall </dev/null >/dev/null
  assert_file "$HOME/.local/bin/fzp"
}

# A templates folder that holds the home folder (set by hand to a parent of it) is never offered for deletion
test_uninstall_never_offers_a_folder_above_home() {
  make_fake_install
  write_raw_config "templates_dir = ${HOME%/*}"
  assert_not_contains "$("$root/bin/fzp" uninstall </dev/null)" "Delete your templates folder"
}

# ---------------------------------------------------------------------------------------------------------------
# Installer

# Runs the installer from this checkout without a terminal, so every question takes its default
run_installer() { "$root/install.sh" </dev/null 2>&1; }

# How many example templates the repo ships
example_count() { find "$root/examples" -mindepth 2 -maxdepth 2 -type f 2>/dev/null | wc -l; }

test_install_fresh() {
  printf 'export A=1\n' >"$HOME/.bashrc"
  run_installer >"$HOME/out" || { cat "$HOME/out"; flunk "installer failed"; }
  assert_file "$HOME/.local/bin/fzp"
  assert_file "$HOME/.local/lib/fzp/common.sh"
  assert_file "$HOME/.local/share/bash-completion/completions/fzp"
  assert_eq "fzp 0.3.0" "$("$HOME/.local/bin/fzp" --version)"
  assert_contains "$(<"$HOME/.config/fzp/config")" "templates_dir = ~/.local/share/fzp"
  assert_eq "$(example_count)" "$(find "$HOME/.local/share/fzp" -mindepth 2 -type f | wc -l)" "examples copied"
  assert_eq 1 "$(grep -c '^# Added by the fzp installer$' "$HOME/.bashrc")" "marker lines"
  assert_eq 'export A=1' "$(head -n1 "$HOME/.bashrc")"
  assert_eq 'export A=1' "$(<"$HOME/.bashrc.fzp-backup")" "backup"
  assert_no_file "$HOME/.local/lib/fzp/fzf"
  assert_contains "$(<"$HOME/out")" 'Open a new terminal'
  assert_contains "$(<"$HOME/out")" 'GNU awk'
}

test_install_twice() {
  run_installer >/dev/null
  write_raw_config 'templates_dir = ~/mine'
  local out
  out="$(run_installer)"
  assert_contains "$out" "Update fzp 0.3.0 to 0.3.0"
  assert_not_contains "$out" "Where should your templates live"
  assert_eq "templates_dir = ~/mine" "$(<"$HOME/.config/fzp/config")" "config kept"
  assert_eq 1 "$(grep -c '^# Added by the fzp installer$' "$HOME/.bashrc")" "marker lines"
}

test_install_keeps_private_fzf() {
  run_installer >/dev/null
  printf '#!/bin/sh\nexit 0\n' >"$HOME/.local/lib/fzp/fzf"
  chmod +x "$HOME/.local/lib/fzp/fzf"
  rm "$HOME/stubs/fzf"
  run_installer >/dev/null
  assert_file "$HOME/.local/lib/fzp/fzf"
}

test_install_bashrc_symlink() {
  mkdir -p "$HOME/dotfiles"
  printf 'export A=1' >"$HOME/dotfiles/bashrc"
  ln -s "$HOME/dotfiles/bashrc" "$HOME/.bashrc"
  run_installer >/dev/null
  [[ -L "$HOME/.bashrc" ]] || flunk ".bashrc isn't a symlink any more"
  assert_eq $'export A=1\n# Added by the fzp installer' "$(head -n2 "$HOME/dotfiles/bashrc")" \
    "line added after a last line without a newline"
}

test_install_other_fzp_stops() {
  mkdir -p "$HOME/.local/bin"
  printf '#!/bin/sh\necho another tool\n' >"$HOME/.local/bin/fzp"
  chmod +x "$HOME/.local/bin/fzp"
  local status=0 out
  out="$(run_installer)" || status=$?
  assert_eq 1 "$status" status
  assert_contains "$out" "isn't fzp"
  assert_eq "another tool" "$("$HOME/.local/bin/fzp")"
}

test_install_old_fzf_unsupported_cpu() {
  stub_old_fzf
  stub uname 'echo riscv64'
  local out
  out="$(run_installer)"
  assert_contains "$out" "too old"
  assert_contains "$out" "riscv64"
  assert_file "$HOME/.local/bin/fzp"
  assert_no_file "$HOME/.local/lib/fzp/fzf"
}

test_install_fzf_download() {
  [[ "${FZP_TEST_NETWORK:-}" == 1 ]] || skip_test "needs FZP_TEST_NETWORK=1"
  rm "$HOME/stubs/fzf"
  run_installer >"$HOME/out" || { cat "$HOME/out"; flunk "installer failed"; }
  assert_eq "0.74.5" "$("$HOME/.local/lib/fzp/fzf" --version | cut -d' ' -f1)"
}

# ---------------------------------------------------------------------------------------------------------------
# Example templates

test_examples_shape() {
  local f
  assert_eq 12 "$(example_count)" "example count"
  for f in "$root"/examples/*/*; do
    [[ "$(head -n1 "$f")" == "# "?* ]] || flunk "$f: line 1 isn't a \"# \" description"
    if grep -q $'\r' "$f"; then flunk "$f has Windows line endings"; fi
  done
}

test_examples_commands_parse() {
  local f
  for f in "$root"/examples/commands/*.sh; do
    bash -n "$f" || flunk "$f doesn't parse"
  done
}

test_examples_nothing_personal() {
  assert_eq "" "$(grep -rilE 'oriolus|iqua|tiles|jira|@explore|/home/' "$root/examples" || true)"
}

# ---------------------------------------------------------------------------------------------------------------
# Edit and delete

# Templates in the default folder (~/.local/share/fzp), one argument per <category>/<file>
make_templates() {
  local f
  for f in "$@"; do
    mkdir -p "$HOME/.local/share/fzp/${f%/*}"
    printf '# %s\nbody\n' "$f" >"$HOME/.local/share/fzp/$f"
  done
}
t_dir() { echo "$HOME/.local/share/fzp"; }

# Presses key $1 in the picker with template $2 highlighted and $3 in the search line; prints fzf's actions.
# The picker's mode carries over between presses in ~/state, as it does in a real picker.
press() {
  export FZP_STATE="$HOME/state" FZP_TAB="$HOME/tab"
  [[ -f "$FZP_TAB" ]] || echo all >"$FZP_TAB"
  "$root/bin/fzp" _key "$1" "${2:-}" "${3:-}" </dev/null
}

test_key_search_mode() {
  make_templates a/x.md
  assert_eq accept "$(press enter a/x.md)" enter
  assert_eq abort "$(press esc a/x.md)" esc
}

test_keep_open_copies_and_stays() {
  make_templates a/x.md a/y.md
  local out
  out="$(FZP_KEEP=1 press enter a/x.md)"
  assert_contains "$out" "change-header("$'\e[32m'"Copied a/x"$'\e[0m'"  "
  assert_not_contains "$out" accept
  assert_eq body "$(<"$HOME/clipboard")" clipboard
  assert_eq "" "$(FZP_KEEP=1 press enter "")" "nothing highlighted"
  # The hints come back when the cursor moves or the query changes
  assert_contains "$(FZP_KEEP=1 press focus a/y.md)" "change-header(↵ copy"
  assert_eq "" "$(FZP_KEEP=1 press focus a/x.md)" "only once"
  stub fzf 'printf "%s\n" "$@" >"$HOME/fzf-args"; exit 130'
  "$root/bin/fzp" -k </dev/null
  # Before the label action, which would otherwise swallow it
  assert_contains "$(<"$HOME/fzf-args")" "focus:transform([[ ! -e \"\$FZP_STATE.copied\" ]] || $root/bin/fzp _key focus {1} {q})+transform-preview-label:"
}

# _list as fzf would call it, with the picker's state files in ~/state*
list_rows() { FZP_STATE="$HOME/state" FZP_TAB="$HOME/tab" "$root/bin/fzp" _list </dev/null; }

# The list reads descriptions the way the preview does, whatever the file type, and keeps odd file names whole
test_list_descriptions_and_names() {
  local d="$HOME/.local/share/fzp" out
  mkdir -p "$d/web" "$d/my notes"
  printf -- '-- select users\nSELECT 1;\n' >"$d/web/q.sql"
  printf '<!-- page  -->\n<p>\n' >"$d/web/p.html"
  printf '## Title\r\nbody\r\n' >"$d/my notes/crlf.md"
  printf '# eq\nx\n' >"$d/web/a=b.md"
  printf 'no newline' >"$d/web/one"
  out="$(list_rows | sed 's/\x1b\[[0-9;]*m//g; s/\xe2\xa0\x80//g')"
  assert_contains "$out" $'web/q.sql\tweb       \tq\tselect users'
  assert_contains "$out" $'web/p.html\tweb       \tp\tpage'
  assert_contains "$out" $'my notes/crlf.md\tmy notes  \tcrlf\tTitle'
  assert_contains "$out" $'web/a=b.md\tweb       \ta=b\teq'
  assert_contains "$out" $'web/one\tweb       \tone\tno newline'
  # On a category's own tab there's no category column, and nothing from other categories
  echo web >"$HOME/tab"
  out="$(list_rows | sed 's/\x1b\[[0-9;]*m//g; s/\xe2\xa0\x80//g')"
  assert_contains "$out" $'web/q.sql\t\tq\tselect users'
  assert_not_contains "$out" "crlf"
}

test_list_paints_copied_row() {
  make_templates a/x.md a/y.md
  local out
  FZP_KEEP=1 press enter a/x.md >/dev/null
  assert_eq a/x.md "$(<"$HOME/state.copied")" "copied path"
  out="$(list_rows)"
  assert_contains "$(grep '^a/x.md' <<<"$out")" $'\e[1;32mx'
  assert_contains "$(grep '^a/x.md' <<<"$out")" $'\e[32ma/x.md'
  assert_contains "$(grep '^a/x.md' <<<"$out")" $'\e[32ma  \e[0m'   # the category column
  assert_not_contains "$(grep '^a/y.md' <<<"$out")" $'\e[32m'
  assert_contains "$(FZP_KEEP=1 press enter a/x.md)" "reload("
}

test_list_paints_delete_and_error() {
  make_templates a/x.md
  local out
  out="$(FZF_POS=4 press ctrl-x a/x.md)"
  assert_contains "$out" "+wait+pos(1)"   # the row of a/x in the whole list, not fzf's row among matches
  assert_contains "$(list_rows)" $'\e[1;31mx'
  assert_contains "$(list_rows)" $'\e[31ma  \e[0m'   # the category column, red while deleting
  press enter a/x.md wrong >/dev/null
  # A wrong name: only the name gets a red background; the category stays red, the description dim
  out="$(list_rows)"
  assert_contains "$out" $'\e[1;97;41mx'
  assert_contains "$out" $'\e[31ma  \e[0m'
  assert_contains "$out" $'\e[2ma/x.md'
  press change a/x.md w >/dev/null
  assert_not_contains "$(list_rows)" $'\e[1;97;41m'
  press esc a/x.md >/dev/null
  assert_not_contains "$(list_rows)" $'\e[1;31m'
}

# Ctrl-X clears the search line, so the redrawn list is the whole tab: the cursor goes to the template's row
# there, not to its row among the matches
test_delete_with_query_keeps_cursor_on_target() {
  make_templates a/x.md a/y.md a/z.md b/w.md
  assert_contains "$(FZF_POS=1 press ctrl-x a/z.md)" "+wait+pos(3)"
  press esc a/z.md >/dev/null
  echo b >"$HOME/tab"
  assert_contains "$(FZF_POS=4 press ctrl-x b/w.md)" "+wait+pos(1)"
}

# The reload that paints the row moves fzf's focus onto the same row: that must not clear the notice
test_copied_survives_repaint_focus() {
  make_templates a/x.md a/y.md
  FZP_KEEP=1 press enter a/x.md >/dev/null
  assert_eq "" "$(FZP_KEEP=1 press focus a/x.md)" "same row"
  assert_contains "$(FZP_KEEP=1 press focus a/y.md)" "change-header(↵ copy"
}

expire() { FZP_STATE="$HOME/state" "$root/bin/fzp" _expire "$1" </dev/null; }

test_notice_expires() {
  make_templates a/x.md
  local out id
  out="$(FZP_KEEP=1 press enter a/x.md)"
  assert_contains "$out" "bg-transform(sleep 2; "
  id="$(<"$HOME/state.notice")"
  out="$(expire "$id")"
  assert_contains "$out" "change-header(↵ copy"
  assert_contains "$out" "reload("
  assert_no_file "$HOME/state.copied"
  # The wrong-name error expires back to the delete prompt
  press ctrl-x a/x.md >/dev/null
  press enter a/x.md wrong >/dev/null
  id="$(<"$HOME/state.notice")"
  assert_contains "$(expire "$id")" "change-header(Type x to delete.)"
  assert_no_file "$HOME/state.error"
}

test_notice_stale_timer_does_nothing() {
  make_templates a/x.md a/y.md
  local first
  FZP_KEEP=1 press enter a/x.md >/dev/null
  first="$(<"$HOME/state.notice")"
  FZP_KEEP=1 press enter a/y.md >/dev/null
  assert_eq "" "$(expire "$first")"
  assert_eq a/y.md "$(<"$HOME/state.copied")"
}

test_notice_cleared_by_mode_change() {
  make_templates a/x.md
  local id
  FZP_KEEP=1 press enter a/x.md >/dev/null
  id="$(<"$HOME/state.notice")"
  press ctrl-x a/x.md >/dev/null
  assert_eq "" "$(expire "$id")" "copy timer in delete mode"
  press enter a/x.md wrong >/dev/null
  id="$(<"$HOME/state.notice")"
  press esc a/x.md >/dev/null
  assert_eq "" "$(expire "$id")" "error timer after esc"
}

# A clipboard tool that's there but fails isn't reported as a missing one
test_keep_open_copy_failure() {
  make_templates a/x.md
  stub wl-copy 'exit 1'
  stub clip.exe 'exit 1'
  export WAYLAND_DISPLAY=w
  local out
  out="$(FZP_KEEP=1 press enter a/x.md)"
  assert_contains "$out" "Copy failed."
  assert_not_contains "$out" "no clipboard tool"
}

test_delete_asks_in_the_search_line() {
  make_templates a/x.md a/y.md
  local out
  out="$(press ctrl-x a/x.md)"
  assert_contains "$out" "disable-search+clear-query"
  assert_contains "$out" "change-input-label( "$'\e[1;31m'"delete - a/x"$'\e[0m'" )"
  assert_contains "$out" "change-header(Type x to delete.)"
  assert_not_contains "$out" esc
  assert_eq delete "$(head -n1 "$HOME/state")" mode
}

test_delete_wrong_then_right() {
  make_templates a/x.md a/y.md
  press ctrl-x a/x.md >/dev/null
  assert_contains "$(press enter a/y.md wrong)" "That isn't the name."
  assert_file "$(t_dir)/a/x.md"
  # The name typed counts, not the template highlighted at the time
  local out
  out="$(press enter a/y.md x)"
  assert_no_file "$(t_dir)/a/x.md"
  assert_file "$(t_dir)/a/y.md"
  assert_contains "$out" "enable-search"
  assert_contains "$out" "reload("
  assert_eq search "$(head -n1 "$HOME/state")" mode
}

test_delete_error_clears_when_typing() {
  make_templates a/x.md a/y.md
  press ctrl-x a/x.md >/dev/null
  press enter a/x.md wrong >/dev/null
  assert_file "$HOME/state.error"
  # fzf empties the search line after a wrong name, which counts as a change: the error stays
  assert_eq "" "$(press change a/x.md '')" "change to an empty line"
  assert_contains "$(press change a/x.md w)" "change-header(Type x to delete.)+reload("
  assert_no_file "$HOME/state.error"
  assert_eq "" "$(press change a/x.md wr)" "next key typed"
}

test_pick_clears_error_only_after_one() {
  make_templates a/x.md
  stub fzf 'printf "%s\n" "$@" >"$HOME/fzf-args"; exit 130'
  "$root/bin/fzp" </dev/null
  assert_contains "$(<"$HOME/fzf-args")" "change:refresh-preview+transform([[ ! -e \"\$FZP_STATE.error\" ]] || $root/bin/fzp _key change {1} {q})"
}

test_delete_esc_goes_back() {
  make_templates a/x.md
  press ctrl-x a/x.md >/dev/null
  local out
  out="$(press esc a/x.md)"
  assert_contains "$out" "enable-search"
  assert_not_contains "$out" abort
  assert_file "$(t_dir)/a/x.md"
  assert_eq abort "$(press esc a/x.md)" "esc after going back"
}

test_delete_mode_ignores_other_keys() {
  make_templates a/x.md b/y.md
  press ctrl-x a/x.md >/dev/null
  assert_eq "" "$(press tab a/x.md)" tab
  assert_eq "" "$(press ctrl-e a/x.md)" ctrl-e
  assert_eq "" "$(press ctrl-x b/y.md)" ctrl-x
  assert_eq all "$(<"$HOME/tab")" "active tab"
  assert_eq a/x.md "$(sed -n 2p "$HOME/state")" "template being deleted"
}

test_delete_last_template_keeps_folder_without_asking() {
  make_templates a/x.md
  press ctrl-x a/x.md >/dev/null
  assert_not_contains "$(press enter a/x.md x)" "delete category"
  assert_no_file "$(t_dir)/a/x.md"
  assert_file "$(t_dir)/a"
  assert_eq search "$(head -n1 "$HOME/state")" mode
}

# On the tab of an empty category, nothing is highlighted and Ctrl-X asks for the category's name
test_delete_empty_category_on_its_tab() {
  make_templates a/x.md b/y.md
  rm "$(t_dir)/a/x.md"
  echo a >"$HOME/tab"
  local out
  out="$(press ctrl-x '')"
  assert_contains "$out" "change-input-label( "$'\e[1;31m'"delete category - a"$'\e[0m'" )"
  assert_contains "$out" "change-header(Type a to delete.)"
  assert_contains "$(press enter '' wrong)" "That isn't the name."
  assert_file "$(t_dir)/a"
  assert_contains "$(press enter '' a)" "reload("
  assert_no_file "$(t_dir)/a"
  assert_file "$(t_dir)/b/y.md"
  assert_eq search "$(head -n1 "$HOME/state")" mode
}

# The tabs as fzf would draw them, with the picker's state
tabs_now() { FZP_STATE="$HOME/state" FZP_TAB="$HOME/tab" "$root/bin/fzp" _tabs </dev/null; }

# Deleting an empty category: its tab is red text, with a red background for a moment after a wrong name
test_delete_empty_category_tab_colours() {
  make_templates a/x.md b/y.md
  rm "$(t_dir)/a/x.md"
  echo a >"$HOME/tab"
  local id
  assert_contains "$(press ctrl-x '')" "transform-footer("
  assert_contains "$(tabs_now)" $'\e[1;31m a \e[0m'
  assert_not_contains "$(tabs_now)" $'46m a '
  assert_contains "$(press enter '' wrong)" "transform-footer("
  assert_contains "$(tabs_now)" $'\e[1;97;41m a \e[0m'
  id="$(<"$HOME/state.notice")"
  assert_contains "$(expire "$id")" "transform-footer("
  assert_contains "$(tabs_now)" $'\e[1;31m a \e[0m'
  assert_contains "$(press esc '')" "transform-footer("
  assert_contains "$(tabs_now)" $'46m a '
}

test_delete_category_not_offered_elsewhere() {
  make_templates a/x.md b/y.md
  rm "$(t_dir)/a/x.md"
  # On the all tab, a non-empty category tab, or an empty one holding a hidden file
  echo all >"$HOME/tab"
  assert_eq "" "$(press ctrl-x '')" "all tab"
  echo b >"$HOME/tab"
  assert_eq "" "$(press ctrl-x '')" "category with templates"
  : >"$(t_dir)/a/.keep"
  echo a >"$HOME/tab"
  assert_eq "" "$(press ctrl-x '')" "folder with a hidden file"
  assert_file "$(t_dir)/a/.keep"
}

test_delete_name_with_space() {
  make_templates 'a/my file.md' a/y.md
  press ctrl-x 'a/my file.md' >/dev/null
  press enter 'a/my file.md' 'my file' >/dev/null
  assert_no_file "$(t_dir)/a/my file.md"
}

test_delete_name_with_parentheses() {
  make_templates 'a/notes (old).md' a/y.md
  local out
  out="$(press ctrl-x 'a/notes (old).md')"
  assert_contains "$out" "change-input-label{ "$'\e[1;31m'"delete - a/notes (old)"$'\e[0m'" }"
  press enter 'a/notes (old).md' 'notes (old)' >/dev/null
  assert_no_file "$(t_dir)/a/notes (old).md"
}

click() { FZF_COLUMNS=50 FZF_CLICK_FOOTER_LINE="$1" FZF_CLICK_FOOTER_COLUMN="$2" press click-footer "${3:-}" "${4:-}"; }

test_click_selects_category() {
  make_templates commands/c.sh prompts/p.md
  # width 17: line 1 = " all " 1-5, " commands " 8-17; line 2 = " prompts " 1-9
  assert_contains "$(click 1 10 commands/c.sh)" "+first"
  assert_eq commands "$(<"$HOME/tab")"
  click 2 3 commands/c.sh >/dev/null
  assert_eq prompts "$(<"$HOME/tab")" "wrapped line"
  assert_eq "" "$(click 1 7 commands/c.sh)" "gap between tabs"
  assert_eq prompts "$(<"$HOME/tab")"
}

test_click_name_with_space() {
  make_templates "My Prompts/p.md"
  click 2 5 >/dev/null   # " My Prompts " (12 wide) doesn't fit after " all " in 17: line 2, cols 1-12
  assert_eq "My Prompts" "$(<"$HOME/tab")"
}

test_click_ignored_in_delete_mode() {
  make_templates commands/c.sh prompts/p.md
  press ctrl-x commands/c.sh >/dev/null
  assert_eq "" "$(click 2 3 commands/c.sh)"
  assert_eq all "$(<"$HOME/tab")"
}

test_tab_switches_category() {
  make_templates a/x.md b/y.md
  assert_contains "$(press tab a/x.md)" "+first"
  assert_eq a "$(<"$HOME/tab")" "after tab"
  press btab a/x.md >/dev/null
  assert_eq all "$(<"$HOME/tab")" "after shift-tab"
}

# An editor that writes its arguments to ~/args and adds "edited" to the file it opens (its last argument)
stub_editor() { stub myed 'printf "%s\n" "$@" >"$HOME/args"; echo edited >>"${@: -1}"'; }

test_edit_runs_visual() {
  make_templates a/x.md
  stub_editor
  VISUAL="myed --wait" "$root/bin/fzp" _edit a/x.md </dev/null >/dev/null
  assert_eq $'--wait\na/x.md' "$(<"$HOME/args")" "editor arguments"
  assert_eq edited "$(tail -n1 "$(t_dir)/a/x.md")" "last line"
}

test_edit_falls_back_to_editor() {
  make_templates a/x.md
  stub_editor
  EDITOR=myed "$root/bin/fzp" _edit a/x.md </dev/null >/dev/null
  assert_eq a/x.md "$(<"$HOME/args")" "editor arguments"
}

test_edit_key_opens_editor() {
  make_templates a/x.md
  stub_editor
  assert_contains "$(VISUAL=myed press ctrl-e a/x.md)" "execute($root/bin/fzp _edit a/x.md)"
}

test_edit_uses_config_editor_first() {
  make_templates a/x.md
  stub_editor
  mkdir -p "$HOME/.config/fzp"
  printf 'editor = myed --flag\n' >"$HOME/.config/fzp/config"
  VISUAL=nope "$root/bin/fzp" _edit a/x.md </dev/null >/dev/null
  assert_eq $'--flag\na/x.md' "$(<"$HOME/args")" "editor arguments"
  # fzp config keeps the setting
  load_fzp
  load_config
  write_config "$HOME/t"
  assert_contains "$(<"$HOME/.config/fzp/config")" "editor = myed --flag"
}

test_no_editor_set() {
  make_templates a/x.md
  assert_contains "$(press ctrl-e a/x.md)" "No editor is set"
}

test_edit_missing_editor() {
  make_templates a/x.md
  local before
  before="$(<"$(t_dir)/a/x.md")"
  assert_contains "$(VISUAL=nope press ctrl-e a/x.md)" "wasn't found"
  assert_eq "" "$(VISUAL=nope "$root/bin/fzp" _edit a/x.md </dev/null)" "edit output"
  assert_eq "$before" "$(<"$(t_dir)/a/x.md")" "file"
}

test_active_tab_falls_back() {
  make_templates a/x.md
  export FZP_TAB="$HOME/tab"
  echo gone >"$FZP_TAB"
  assert_contains "$("$root/bin/fzp" _list)" "a/x.md"
  assert_eq all "$(<"$FZP_TAB")" "active tab"
}

test_pick_has_edit_delete_keys() {
  make_templates a/x.md
  stub fzf 'printf "%s\n" "$@" >"$HOME/fzf-args"; exit 130'
  "$root/bin/fzp" </dev/null
  local args
  args="$(<"$HOME/fzf-args")"
  assert_contains "$args" "ctrl-e:transform($root/bin/fzp _key ctrl-e {1} {q})"
  assert_contains "$args" "ctrl-x:transform($root/bin/fzp _key ctrl-x {1} {q})"
  assert_contains "$args" "esc:transform($root/bin/fzp _key esc {1} {q})"
  assert_contains "$args" "^E edit  ·  ^X delete"
}

test_callbacks_ignore_missing_file() {
  make_templates a/x.md
  assert_eq "" "$(press ctrl-x '')" "delete with nothing highlighted"
  assert_eq "" "$(press ctrl-e nope.md)" "edit of a missing file"
  assert_eq search "$(head -n1 "$HOME/state" 2>/dev/null || echo search)" mode
}

# ---------------------------------------------------------------------------------------------------------------
# Runner

tmp_root="$(mktemp -d)"
trap 'rm -rf "$tmp_root"' EXIT
pattern="${1:-.}"
passed=0 failed=0 skipped=0
for t in $(declare -F | awk '{ print $3 }' | grep '^test_' | grep -E -- "$pattern"); do
  log="$tmp_root/$t.log"
  (
    set -e
    sandbox
    "$t"
  ) >"$log" 2>&1
  status=$?
  if (( status == 0 )); then
    printf 'ok    %s\n' "$t"
    passed=$((passed + 1))
  elif (( status == 200 )); then
    printf 'skip  %s (%s)\n' "$t" "$(tail -n1 "$log")"
    skipped=$((skipped + 1))
  else
    printf 'FAIL  %s\n' "$t"
    sed 's/^/      /' "$log"
    failed=$((failed + 1))
  fi
done
printf '\n%d passed, %d failed, %d skipped\n' "$passed" "$failed" "$skipped"
(( failed == 0 && passed + skipped > 0 ))
