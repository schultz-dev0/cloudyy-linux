#!/usr/bin/env bash
# llama.cpp model management helpers for Command Center. Models are GGUF files under ~/models.
set -euo pipefail

models_dir="${LLAMA_MODELS_DIR:-$HOME/models}"

# Resolve a name from llama-models.sh (path relative to models_dir) to a file; refuse path escapes.
model_path() {
  local name="$1"
  [[ -n "$name" && "$name" != *..* && -f "$models_dir/$name" ]] || exit 1
  printf '%s/%s' "$models_dir" "$name"
}

list_installed() {
  bash "$(dirname "$0")/llama-models.sh" | jq -c '{name}'
}

# spec: user/repo or user/repo:quant (e.g. bartowski/phi-4-GGUF:Q4_K_M)
run_pull() {
  local spec="$1" repo quant include
  [[ -n "$spec" ]] || exit 1
  repo="${spec%%:*}"
  quant=""
  [[ "$spec" == *:* ]] && quant="${spec#*:}"
  include="*${quant}*.gguf"
  notify-send "llama.cpp" "Downloading ${repo}..." -t 3000 2>/dev/null || true
  kitty --hold --class "llama_pull" --title "Pulling ${repo}" \
    -e hf download "$repo" --include "$include" --local-dir "$models_dir/${repo#*/}" &
}

run_pull_custom() {
  kitty --class "llama_pull" --title "Download GGUF" \
    -e sh -c 'read -rp "HF repo (user/repo[:quant]): " spec; [ -n "$spec" ] && exec bash "$0" pull "$spec"' "$0" &
}

run_info() {
  local path
  path=$(model_path "$1")
  kitty --hold --class "llama_info" --title "Info — $1" \
    -e sh -c 'ls -lh "$1"; echo; llama-cli --version 2>&1 | head -3; echo; read -rp "Press Enter to close"' sh "$path" &
}

run_remove() {
  local path
  path=$(model_path "$1")
  if rm -- "$path"; then
    notify-send "llama.cpp" "Deleted: $1" -t 2000 2>/dev/null || true
  else
    notify-send "llama.cpp" "Failed to delete: $1" -u critical 2>/dev/null || true
    exit 1
  fi
}

cmd="${1:-}"
case "$cmd" in
  list-installed) list_installed ;;
  pull) run_pull "${2:-}" ;;
  pull-custom) run_pull_custom ;;
  info) run_info "${2:-}" ;;
  remove) run_remove "${2:-}" ;;
  *)
    echo "usage: llama-mgmt.sh {list-installed|pull SPEC|pull-custom|info NAME|remove NAME}" >&2
    exit 1
    ;;
esac
