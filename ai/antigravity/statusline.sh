#!/usr/bin/env zsh

# Antigravity CLI status line (macOS / Linux zsh).
# Receives session state JSON on stdin and prints a single ANSI-colored line.

[[ -z "$TERM" || "$TERM" == "dumb" ]] && export TERM=xterm-256color

input=$(cat)
[ -z "$input" ] && exit 0

# Extract all fields in one jq call using ASCII unit separator (\x1f) so empty
# fields are preserved positionally by `read`.
JQ_FILTER='
[
  (.terminal_width // 0 | tostring),
  (.workspace.current_dir // .cwd // ""),
  "_"
] | join("\u001f")
'

JQ_OUT=$(printf '%s' "$input" | jq -r "$JQ_FILTER" 2>/dev/null) || exit 0
[ -z "$JQ_OUT" ] && exit 0
IFS=$'\x1f' read -r JSON_WIDTH CURRENT_DIR _ <<< "$JQ_OUT"

# Resolve terminal width: prefer JSON payload, then COLUMNS, then tput, then 80.
if (( JSON_WIDTH > 0 )); then
  TERM_WIDTH=$JSON_WIDTH
elif (( COLUMNS > 0 )); then
  TERM_WIDTH=$COLUMNS
else
  TERM_WIDTH=$(tput cols 2>/dev/null || echo 80)
fi
LINE_WIDTH=$TERM_WIDTH
(( LINE_WIDTH < 1 )) && LINE_WIDTH=1

# Escape literal '%' so dynamic values survive `print -P` intact.
escape_prompt() {
  print -r -- "${1//\%/%%}"
}

# Shorten directory path using $HOME -> ~.
SHORT_DIR=""
if [ -n "$CURRENT_DIR" ]; then
  if [[ "$CURRENT_DIR" == "$HOME" ]]; then
    SHORT_DIR="~"
  elif [[ "$CURRENT_DIR" == "$HOME/"* ]]; then
    SHORT_DIR="~${CURRENT_DIR#"$HOME"}"
  else
    SHORT_DIR="$CURRENT_DIR"
  fi
fi

# Git info from a single `git status` call to stay well within the 300ms throttle.
GIT_PART=""
if [ -n "$CURRENT_DIR" ] && [ -d "$CURRENT_DIR" ]; then
  BRANCH=""
  AHEAD=0
  BEHIND=0
  STAGED=0
  UNSTAGED=0
  UNTRACKED=0
  while IFS= read -r line; do
    if [[ "$line" == "## "* ]]; then
      head="${line#\#\# }"
      if [[ "$head" == *"(no branch)"* ]]; then
        BRANCH=""
      elif [[ "$head" == "No commits yet on "* ]]; then
        BRANCH="${head#No commits yet on }"
      elif [[ "$head" == "Initial commit on "* ]]; then
        BRANCH="${head#Initial commit on }"
      else
        BRANCH="${head%%...*}"
        BRANCH="${BRANCH%% \[*}"
        [[ "$line" =~ "ahead ([0-9]+)" ]] && AHEAD="${match[1]}"
        [[ "$line" =~ "behind ([0-9]+)" ]] && BEHIND="${match[1]}"
      fi
    elif [[ "$line" == "??"* ]]; then
      (( UNTRACKED++ ))
    elif (( ${#line} >= 2 )); then
      x="${line[1,1]}"
      y="${line[2,2]}"
      [[ "$x" != " " && "$x" != "?" && "$x" != "!" ]] && (( STAGED++ ))
      [[ "$y" != " " && "$y" != "?" && "$y" != "!" ]] && (( UNSTAGED++ ))
    fi
  done <<< "$(git -C "$CURRENT_DIR" status --porcelain=v1 --branch --untracked-files=all 2>/dev/null)"

  if [ -n "$BRANCH" ]; then
    GIT_INDICATORS=""
    (( BEHIND > 0 )) && GIT_INDICATORS+=" ⇣${BEHIND}"
    (( AHEAD > 0 )) && GIT_INDICATORS+=" ⇡${AHEAD}"
    (( STAGED > 0 )) && GIT_INDICATORS+=" +${STAGED}"
    (( UNSTAGED > 0 )) && GIT_INDICATORS+=" !${UNSTAGED}"
    (( UNTRACKED > 0 )) && GIT_INDICATORS+=" ?${UNTRACKED}"
    GIT_PART=" %F{green}󰘬 $(escape_prompt "$BRANCH")%F{yellow}${GIT_INDICATORS}%f"
  fi
fi

# Visible width of a prompt string: expand prompt escapes and strip ANSI codes.
# Nerd Font icons count as one column, matching how the terminal UI measures the line.
visible_length() {
  emulate -L zsh
  setopt extendedglob
  local stripped=${${(%)1}//$'\e'\[[0-9;]##[a-zA-Z]/}
  print -r -- ${#stripped}
}

# Hide the user@host on machines that export STATUSLINE_HIDE_HOST=1.
USER_NAME="${USER:-$(whoami)}"
HOST_NAME="$(hostname -s)"
if [[ $STATUSLINE_HIDE_HOST == (1|true|yes) ]]; then
  RIGHT_PLAIN=""
else
  RIGHT_PLAIN="%F{15}%B󰣙 $(escape_prompt "${USER_NAME:l}")@$(escape_prompt "${HOST_NAME:u}")%f%b"
fi
RIGHT_LEN=$(visible_length "$RIGHT_PLAIN")

# Truncate the directory (keeping its tail) when the whole line would not fit.
# Keep at least 1 space between the left and right parts when hostname is shown.
FIXED_LEN=$(visible_length "$GIT_PART")
(( RIGHT_LEN > 0 )) && FIXED_LEN=$((FIXED_LEN + RIGHT_LEN + 1))
DIR_BUDGET=$((LINE_WIDTH - FIXED_LEN))
if [ -n "$SHORT_DIR" ] && (( ${#SHORT_DIR} > DIR_BUDGET )); then
  if (( DIR_BUDGET > 1 )); then
    TAIL=$((DIR_BUDGET - 1))
    SHORT_DIR="…${SHORT_DIR[-TAIL,-1]}"
  else
    SHORT_DIR="…"
  fi
fi

LEFT_PLAIN="%F{blue}$(escape_prompt "$SHORT_DIR")%f${GIT_PART}"
if (( RIGHT_LEN > 0 )); then
  LEFT_LEN=$(visible_length "$LEFT_PLAIN")
  SPACING=$((LINE_WIDTH - LEFT_LEN - RIGHT_LEN))
  (( SPACING < 1 )) && SPACING=1
  print -P -- "${LEFT_PLAIN}$(printf '%*s' $SPACING)${RIGHT_PLAIN}"
else
  print -P -- "${LEFT_PLAIN}"
fi
