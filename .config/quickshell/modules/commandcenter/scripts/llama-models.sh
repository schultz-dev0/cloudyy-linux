#!/usr/bin/env bash
# List local GGUF models (under ~/models) as JSON lines for Command Center.
set -euo pipefail

models_dir="${LLAMA_MODELS_DIR:-$HOME/models}"
[[ -d "$models_dir" ]] || exit 0

# mmproj files are vision projectors, not runnable models
find "$models_dir" -name '*.gguf' ! -name 'mmproj*' -printf '%P\n' | sort | while IFS= read -r name; do
  jq -cn --arg name "$name" '{type:"llama_model",name:$name}'
done
