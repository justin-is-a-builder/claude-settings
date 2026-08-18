#!/bin/bash

set -u

input=$(cat)

# --- ANSI palette ---
RESET=$'\033[0m'
SEP=$'\033[2m | \033[0m'
C_BLUE=$'\033[34m'
C_CYAN=$'\033[36m'
C_GRAY=$'\033[37m'
C_GREEN=$'\033[32m'
C_MAGENTA=$'\033[35m'
C_YELLOW=$'\033[33m'
C_RED=$'\033[31m'

jqr() { printf '%s' "$input" | jq -r "$1" 2>/dev/null; }

# --- fields from stdin JSON ---
cost=$(jqr '.cost.total_cost_usd // 0')
dur_ms=$(jqr '.cost.total_duration_ms // 0')
ctx=$(jqr '.context_window.used_percentage // 0' | cut -d. -f1)
session_id=$(jqr '.session_id // "unknown"')
cwd=$(jqr '.cwd // .workspace.current_dir // empty')
repo_host=$(jqr '.workspace.repo.host // empty')
repo_owner=$(jqr '.workspace.repo.owner // empty')
repo_name=$(jqr '.workspace.repo.name // empty')
pr_num=$(jqr '.pr.number // empty')
pr_state=$(jqr '.pr.review_state // "open"')

# sanitize numerics (fallback 0 on null/absent/garbage)
case "$cost"   in ''|*[!0-9.]*) cost=0 ;; esac
case "$dur_ms" in ''|*[!0-9.]*) dur_ms=0 ;; esac
case "$ctx"    in ''|*[!0-9.]*) ctx=0 ;; esac

# --- cost: always shown, $0.00 fallback ---
cost_str=$(printf '$%.2f' "$cost")

# --- duration: adaptive 45s / 12m 34s / 1h 23m ---
dur_s=$(( ${dur_ms%.*} / 1000 ))
if [ "$dur_s" -lt 60 ]; then
  dur_str="${dur_s}s"
elif [ "$dur_s" -lt 3600 ]; then
  dur_str="$((dur_s / 60))m $((dur_s % 60))s"
else
  dur_str="$((dur_s / 3600))h $(( (dur_s % 3600) / 60 ))m"
fi

# --- context window ---
bar_colour="${C_GREEN}"
[ "$ctx" -ge 70 ] && bar_colour="${C_YELLOW}"
[ "$ctx" -ge 90 ] && bar_colour="${C_RED}"
bar_filled=$((ctx / 10))
bar_empty=$((10 - bar_filled))
printf -v fill "%${bar_filled}s"; printf -v pad "%${bar_empty}s"
bar="${fill// /█}${pad// /░}"
ctx_seg="${bar_colour}${bar}${RESET} ${bar_colour}${ctx}%${RESET}"

# --- git segment (cached 5s, keyed by session_id) ---
git_seg=""
cache="${TMPDIR:-/tmp}/claude-sl-git-${session_id}"
now=$(date +%s)
fresh=0
if [ -f "$cache" ]; then
  mtime=$(stat -f %m "$cache" 2>/dev/null || stat -c %Y "$cache" 2>/dev/null || echo 0)
  [ $((now - ${mtime:-0})) -lt 5 ] && fresh=1
fi

if [ "$fresh" -eq 1 ]; then
  git_seg=$(cat "$cache" 2>/dev/null)
elif [ -n "$cwd" ] && git -C "$cwd" --no-optional-locks rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  branch=$(git -C "$cwd" --no-optional-locks symbolic-ref --short -q HEAD 2>/dev/null)
  [ -z "$branch" ] && branch=$(git -C "$cwd" --no-optional-locks rev-parse --short HEAD 2>/dev/null)
  counts=$(git -C "$cwd" --no-optional-locks status --porcelain 2>/dev/null | awk '
    { x=substr($0,1,1); y=substr($0,2,1) }
    x!=" " && x!="?" { st++ }
    y!=" " && y!="?" { un++ }
    x=="?"           { ut++ }
    END { printf "%d %d %d", st+0, un+0, ut+0 }')
  set -- $counts
  chg=""
  [ "${1:-0}" -gt 0 ] 2>/dev/null && chg="${chg} +${1}"
  [ "${2:-0}" -gt 0 ] 2>/dev/null && chg="${chg} ~${2}"
  [ "${3:-0}" -gt 0 ] 2>/dev/null && chg="${chg} ?${3}"
  git_seg="${C_MAGENTA}${branch}${RESET}${C_YELLOW}${chg}${RESET}"
  printf '%s' "$git_seg" > "$cache" 2>/dev/null || true
else
  : > "$cache" 2>/dev/null || true   # not a repo: cache the empty result too
fi

# --- github repo segment (from JSON only; never shells out to gh) ---
repo_seg=""
if [ -n "$repo_owner" ] && [ -n "$repo_name" ]; then
  r="${repo_owner}/${repo_name}"
  [ -n "$repo_host" ] && [ "$repo_host" != "github.com" ] && r="${repo_host}/${r}"
  repo_seg="${C_BLUE}${r}${RESET}"
fi

# --- PR segment (from JSON only) ---
pr_seg=""
if [ -n "$pr_num" ]; then
  case "$pr_state" in
    approved)           pc=$C_GREEN ;;
    changes_requested)  pc=$C_RED ;;
    *)                  pc=$C_YELLOW ;;
  esac
  pr_seg="${pc}PR#${pr_num} ${pr_state}${RESET}"
fi

# --- assemble ---
line2="${C_GREEN}${cost_str}${RESET}${SEP}${C_CYAN}${dur_str}${RESET}"

line1=""
add_seg() { if [ -z "$line1" ]; then line1="$1"; else line1="${line1}${SEP}$1"; fi; }
[ -n "$repo_seg" ] && add_seg "$repo_seg"
[ -n "$git_seg"  ] && add_seg "$git_seg"
[ -n "$pr_seg"   ] && add_seg "$pr_seg"

if [ -n "$line1" ]; then
  add_seg "$ctx_seg"
  printf '%s\n%s\n' "$line1" "$line2"
else
  printf '%s%s%s\n' "$line2" "$SEP" "$ctx_seg"
fi
