#!/usr/bin/env bash
set -euo pipefail

# Manages Prefill's local llama-server stack (Local Jev via Laya + Local Writer).
# Models live in ~/.prefill/models.
#
# Usage:
#   scripts/local-stack.sh pull-jev
#   scripts/local-stack.sh pull-writer [qwen3.5-4b | qwen3.5-9b | gemma4-e4b | inkling2-mini]
#   scripts/local-stack.sh start [writer-model-filename.gguf]
#   scripts/local-stack.sh stop
#   scripts/local-stack.sh status

MODELS_DIR="${PREFILL_MODELS_DIR:-$HOME/.prefill/models}"
RUN_DIR="$HOME/.prefill/run"
JEV_PORT="${PREFILL_JEV_PORT:-8081}"
WRITER_PORT="${PREFILL_WRITER_PORT:-8080}"

mkdir -p "$MODELS_DIR" "$RUN_DIR"

download() {
  local url="$1"
  local dest="$2"
  echo "Downloading $(basename "$dest")..."
  curl -fL -C - --progress-bar -o "$dest" "$url"
}

cmd="${1:-help}"
case "$cmd" in
  pull-jev)
    download "https://huggingface.co/ggml-org/Laya-GGUF/resolve/main/Laya-Q8_0.gguf" "$MODELS_DIR/Laya-Q8_0.gguf"
    ;;

  pull-writer)
    preset="${2:-qwen3.5-4b}"
    case "$preset" in
      qwen3.5-4b)
        download "https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/main/Qwen3.5-4B-Q4_K_M.gguf" "$MODELS_DIR/Qwen3.5-4B-Q4_K_M.gguf"
        ;;
      qwen3.5-9b)
        download "https://huggingface.co/unsloth/Qwen3.5-9B-GGUF/resolve/main/Qwen3.5-9B-Q4_K_M.gguf" "$MODELS_DIR/Qwen3.5-9B-Q4_K_M.gguf"
        ;;
      gemma4-e4b)
        download "https://huggingface.co/google/gemma-4-E4B-it-qat-q4_0-gguf/resolve/main/gemma-4-E4B_q4_0-it.gguf" "$MODELS_DIR/gemma-4-E4B_q4_0-it.gguf"
        ;;
      inkling2-mini)
        download "https://huggingface.co/unsloth/Inkling-2-Mini-GGUF/resolve/main/Inkling-2-Mini-UD-IQ4_XS.gguf" "$MODELS_DIR/Inkling-2-Mini-UD-IQ4_XS.gguf"
        ;;
      *)
        echo "Unknown preset: $preset (choose: qwen3.5-4b, qwen3.5-9b, gemma4-e4b, inkling2-mini)" >&2
        exit 1
        ;;
    esac
    ;;

  start)
    # 1. Start local Jev (Laya) if downloaded
    if [[ -f "$MODELS_DIR/Laya-Q8_0.gguf" ]]; then
      if [[ -f "$RUN_DIR/jev.pid" ]] && kill -0 "$(cat "$RUN_DIR/jev.pid")" 2>/dev/null; then
        echo "Local Jev already running (pid $(cat "$RUN_DIR/jev.pid")) on :$JEV_PORT"
      else
        nohup llama-server -m "$MODELS_DIR/Laya-Q8_0.gguf" --host 127.0.0.1 --port "$JEV_PORT" -b 2048 -ub 2048 \
          > "$RUN_DIR/jev.log" 2>&1 &
        echo $! > "$RUN_DIR/jev.pid"
        echo "Started Local Jev (Laya) pid=$! on http://127.0.0.1:$JEV_PORT"
      fi
    else
      echo "Skipping Local Jev: $MODELS_DIR/Laya-Q8_0.gguf not found (run: scripts/local-stack.sh pull-jev)"
    fi

    # 2. Start local Writer
    writer_file="${2:-}"
    if [[ -z "$writer_file" ]]; then
      writer_file="$(ls -1 "$MODELS_DIR"/*.gguf 2>/dev/null | grep -v 'Laya-' | grep -v 'mmproj' | head -n 1 || true)"
    elif [[ ! -f "$writer_file" && -f "$MODELS_DIR/$writer_file" ]]; then
      writer_file="$MODELS_DIR/$writer_file"
    fi

    if [[ -n "$writer_file" && -f "$writer_file" ]]; then
      if [[ -f "$RUN_DIR/writer.pid" ]] && kill -0 "$(cat "$RUN_DIR/writer.pid")" 2>/dev/null; then
        echo "Local Writer already running (pid $(cat "$RUN_DIR/writer.pid")) on :$WRITER_PORT"
      else
        extra_args=(--ctx-size 16384 --cache-ram 4096 --jinja)
        # Disable chain-of-thought for fast Qwen3.5 inline autocomplete unless overridden
        if [[ "$(basename "$writer_file")" == Qwen3.5* ]]; then
          extra_args+=(--reasoning off)
        fi
        nohup llama-server -m "$writer_file" --host 127.0.0.1 --port "$WRITER_PORT" "${extra_args[@]}" \
          > "$RUN_DIR/writer.log" 2>&1 &
        echo $! > "$RUN_DIR/writer.pid"
        echo "Started Local Writer ($(basename "$writer_file")) pid=$! on http://127.0.0.1:$WRITER_PORT/v1"
      fi
    else
      echo "No writer GGUF found in $MODELS_DIR (run: scripts/local-stack.sh pull-writer qwen3.5-4b)"
    fi
    ;;

  stop)
    for name in jev writer; do
      if [[ -f "$RUN_DIR/$name.pid" ]]; then
        pid="$(cat "$RUN_DIR/$name.pid")"
        kill "$pid" 2>/dev/null && echo "Stopped $name (pid $pid)" || true
        rm -f "$RUN_DIR/$name.pid"
      fi
    done
    ;;

  status)
    for name in jev writer; do
      if [[ -f "$RUN_DIR/$name.pid" ]] && kill -0 "$(cat "$RUN_DIR/$name.pid")" 2>/dev/null; then
        pid="$(cat "$RUN_DIR/$name.pid")"
        rss_mb="$(ps -o rss= -p "$pid" | awk '{printf "%.1f MB", $1/1024}')"
        echo "$name: RUNNING (pid $pid, RSS $rss_mb)"
      else
        echo "$name: stopped"
      fi
    done
    echo "Models in $MODELS_DIR:"
    ls -lh "$MODELS_DIR"/*.gguf 2>/dev/null || echo "  (none)"
    ;;

  *)
    sed -n '3,12p' "$0"
    ;;
esac
