#!/usr/bin/env zsh

# Antigravity CLI status line (macOS / Linux zsh).
# Receives session state JSON on stdin and prints a single ANSI-colored line.

[[ -z "$TERM" || "$TERM" == "dumb" ]] && export TERM=xterm-256color

input=$(cat)
[ -z "$input" ] && exit 0

# Extract all fields in one jq call using ASCII unit separator (\x1f) so empty
# fields are preserved positionally by `read`.
JQ_FILTER='
def valid_bucket($b):
  if ($b | type) == "object" and ($b.disabled != true) and ($b.remaining_fraction != null)
  then $b else null end;

def pick_bucket($q; $p1; $p2; $suffix):
  if ($q | type) != "object" then ""
  else
    (
      valid_bucket($q[$p1 + $suffix])
      // valid_bucket($q[$p2 + $suffix])
      // (
        [ $q | to_entries[]
          | select(.key | endswith($suffix))
          | valid_bucket(.value)
          | select(. != null)
        ][0]
      )
    )
    | if . != null then (.remaining_fraction * 100 | round | tostring) else "" end
  end;

("\(.model.id // "") \(.model.display_name // "")" | ascii_downcase) as $m |
(if ($m | test("claude|anthropic|sonnet|opus|haiku|gpt|openai")) then "3p-" else "gemini-" end) as $p1 |
(if $p1 == "gemini-" then "3p-" else "gemini-" end) as $p2 |
[
  (.terminal_width // 0 | tostring),
  (.model.display_name // .model.id // ""),
  (.workspace.current_dir // .cwd // ""),
  (if .context_window.remaining_percentage != null then (.context_window.remaining_percentage | round | tostring) else "" end),
  (.cycle_mode // ""),
  pick_bucket(.quota; $p1; $p2; "5h"),
  pick_bucket(.quota; $p1; $p2; "weekly"),
  "_"
] | join("\u001f")
'

JQ_OUT=$(printf '%s' "$input" | jq -r "$JQ_FILTER" 2>/dev/null) || exit 0
[ -z "$JQ_OUT" ] && exit 0
IFS=$'\x1f' read -r JSON_WIDTH MODEL_DISPLAY CURRENT_DIR CONTEXT_REMAINING CYCLE_MODE QUOTA_5H QUOTA_WK _ <<< "$JQ_OUT"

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

pct_color() {
  if (( $1 > 70 )); then
    print -r -- "green"
  elif (( $1 > 40 )); then
    print -r -- "yellow"
  else
    print -r -- "red"
  fi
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

# Right side segments: MODE | MODEL | CONTEXT | QUOTA
RIGHT_SEGMENTS=()

case "$CYCLE_MODE" in
  "") ;;
  plan)
    RIGHT_SEGMENTS+=("%F{cyan}PLAN%f")
    ;;
  auto)
    RIGHT_SEGMENTS+=("%F{magenta}AUTO%f")
    ;;
  accept-edits)
    RIGHT_SEGMENTS+=("%F{yellow}EDITS%f")
    ;;
  default)
    RIGHT_SEGMENTS+=("DEFAULT")
    ;;
  *)
    RIGHT_SEGMENTS+=("%F{cyan}$(escape_prompt "${CYCLE_MODE:u}")%f")
    ;;
esac

if [ -n "$MODEL_DISPLAY" ]; then
  [[ "$MODEL_DISPLAY" == *" context)" ]] && MODEL_DISPLAY=${MODEL_DISPLAY%%" ("*}
  RIGHT_SEGMENTS+=("$(escape_prompt "$MODEL_DISPLAY")")
fi

if [ -n "$CONTEXT_REMAINING" ]; then
  CTX_COLOR=$(pct_color "$CONTEXT_REMAINING")
  if (( CONTEXT_REMAINING > 70 )); then
    CTX_ICON="󰆼"
  else
    CTX_ICON="󱘺"
  fi
  RIGHT_SEGMENTS+=("%F{${CTX_COLOR}}${CTX_ICON} ${CONTEXT_REMAINING}%%%f")
fi

if [ -n "$QUOTA_5H" ] || [ -n "$QUOTA_WK" ]; then
  QUOTA_ITEMS=()
  if [ -n "$QUOTA_5H" ]; then
    Q5_COLOR=$(pct_color "$QUOTA_5H")
    QUOTA_ITEMS+=("%F{${Q5_COLOR}}5h ${QUOTA_5H}%%%f")
  fi
  if [ -n "$QUOTA_WK" ]; then
    QW_COLOR=$(pct_color "$QUOTA_WK")
    QUOTA_ITEMS+=("%F{${QW_COLOR}}wk ${QUOTA_WK}%%%f")
  fi
  RIGHT_SEGMENTS+=("${(j: · :)QUOTA_ITEMS}")
fi

RIGHT_PLAIN="${(j: | :)RIGHT_SEGMENTS}"

# Visible width of a prompt string: expand prompt escapes and strip ANSI codes.
# Nerd Font icons count as one column, matching how the terminal UI measures the line.
visible_length() {
  emulate -L zsh
  setopt extendedglob
  local stripped=${${(%)1}//$'\e'\[[0-9;]##[a-zA-Z]/}
  print -r -- ${#stripped}
}

RIGHT_LEN=$(visible_length "$RIGHT_PLAIN")

# Hide the hostname on machines that export STATUSLINE_HIDE_HOST=1.
HOST_NAME="󰣙 $(hostname -s)"
if [[ $STATUSLINE_HIDE_HOST == (1|true|yes) ]]; then
  HOST_PART=""
else
  HOST_PART="%F{15}%B$(escape_prompt "${HOST_NAME:u}")%f%b "
fi

# Truncate the directory (keeping its tail) when the whole line would not fit.
# Keep at least 1 space between the left and right parts.
FIXED_LEN=$(( $(visible_length "$HOST_PART") + $(visible_length "$GIT_PART") ))
DIR_BUDGET=$((LINE_WIDTH - 1 - RIGHT_LEN - FIXED_LEN))
if [ -n "$SHORT_DIR" ] && (( ${#SHORT_DIR} > DIR_BUDGET )); then
  if (( DIR_BUDGET > 1 )); then
    TAIL=$((DIR_BUDGET - 1))
    SHORT_DIR="…${SHORT_DIR[-TAIL,-1]}"
  else
    SHORT_DIR="…"
  fi
fi

LEFT_PLAIN="${HOST_PART}%F{blue}$(escape_prompt "$SHORT_DIR")%f${GIT_PART}"
LEFT_LEN=$(visible_length "$LEFT_PLAIN")

SPACING=$((LINE_WIDTH - LEFT_LEN - RIGHT_LEN))
(( SPACING < 1 )) && SPACING=1

STATUS_LINE="${LEFT_PLAIN}$(printf '%*s' $SPACING)${RIGHT_PLAIN}"
print -P -- "${STATUS_LINE}"
