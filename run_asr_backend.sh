#!/usr/bin/env bash
clear
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

LOG_DIR="$SCRIPT_DIR/logs"
mkdir -p "$LOG_DIR"

# ASR 1.7B 模型
#LLAMA_MODEL="models/1.7B/Qwen3-ASR-1.7B-Q8_0.gguf"
#LLAMA_MMPROJ="models/1.7B/mmproj-Qwen3-ASR-1.7B-Q8_0.gguf"

# ASR 0.6B 模型（來自 huggingface/ggml-org - Q8量化）
#LLAMA_MODEL="models/Qwen3-ASR-0.6B-Q8_0.gguf"
#LLAMA_MMPROJ="models/mmproj-Qwen3-ASR-0.6B-Q8_0.gguf"

# ASR 0.6B 模型（來自 huggingface/mradermacher - Q4_K_M量化）
LLAMA_MODEL="models/mradermacher-Qwen3-ASR-0.6B.Q4_K_M.gguf"
LLAMA_MMPROJ="models/mradermacher-mmproj-Qwen3-ASR-0.6B-Q8_0.gguf"

LLAMA_LOG="$LOG_DIR/llama-server.log"
UVICORN_LOG="$LOG_DIR/uvicorn.log"

CPU_THREADS="${ASR_THREADS:-14}"
CTX_SIZE="${ASR_CTX_SIZE:-4096}"
BATCH_SIZE="${ASR_BATCH_SIZE:-256}"
UBATCH_SIZE="${ASR_UBATCH_SIZE:-128}"
STREAM_WINDOW_SECONDS="${ASR_STREAM_WINDOW_SECONDS:-6}"  #8秒的流式窗口
INFER_EVERY_N_CHUNKS="${ASR_INFER_EVERY_N_CHUNKS:-1}"    #2個chunk推論一次

export ASR_STREAM_WINDOW_SECONDS
export ASR_INFER_EVERY_N_CHUNKS

if ! command -v llama-server >/dev/null 2>&1; then
  echo "[ERROR] llama-server not found in PATH"
  exit 1
fi

if ! command -v uvicorn >/dev/null 2>&1; then
  echo "[ERROR] uvicorn not found in PATH"
  exit 1
fi

if [[ ! -f "$LLAMA_MODEL" ]]; then
  echo "[ERROR] model file not found: $LLAMA_MODEL"
  exit 1
fi

if [[ ! -f "$LLAMA_MMPROJ" ]]; then
  echo "[ERROR] mmproj file not found: $LLAMA_MMPROJ"
  exit 1
fi

cleanup() {
  echo
  echo "[INFO] stopping services..."

  if [[ -n "${UVICORN_PID:-}" ]] && kill -0 "$UVICORN_PID" 2>/dev/null; then
    kill "$UVICORN_PID" 2>/dev/null || true
    wait "$UVICORN_PID" 2>/dev/null || true
  fi

  if [[ -n "${LLAMA_PID:-}" ]] && kill -0 "$LLAMA_PID" 2>/dev/null; then
    kill "$LLAMA_PID" 2>/dev/null || true
    wait "$LLAMA_PID" 2>/dev/null || true
  fi

  echo "[INFO] stopped"
}
trap cleanup INT TERM EXIT

echo "[FLOW] cloudflare -> index.html -> handle.php -> FastAPI(server.py) -> llama-server(8080)"
echo "[FLOW] 推論進度顯示: console + logs/llama-server.log"

echo "[INFO] starting llama-server on 127.0.0.1:8080"
LLAMA_HELP="$(llama-server --help 2>&1 || true)"
LLAMA_ARGS=(
  -m "$LLAMA_MODEL"
  --mmproj "$LLAMA_MMPROJ"
)

if grep -q -- "--threads" <<<"$LLAMA_HELP"; then
  LLAMA_ARGS+=(--threads "$CPU_THREADS")
elif grep -q -- " -t," <<<"$LLAMA_HELP"; then
  LLAMA_ARGS+=(-t "$CPU_THREADS")
fi

if grep -q -- "--ctx-size" <<<"$LLAMA_HELP"; then
  LLAMA_ARGS+=(--ctx-size "$CTX_SIZE")
elif grep -q -- " -c," <<<"$LLAMA_HELP"; then
  LLAMA_ARGS+=(-c "$CTX_SIZE")
fi

if grep -q -- "--batch-size" <<<"$LLAMA_HELP"; then
  LLAMA_ARGS+=(--batch-size "$BATCH_SIZE")
elif grep -q -- " -b," <<<"$LLAMA_HELP"; then
  LLAMA_ARGS+=(-b "$BATCH_SIZE")
fi

if grep -q -- "--ubatch-size" <<<"$LLAMA_HELP"; then
  LLAMA_ARGS+=(--ubatch-size "$UBATCH_SIZE")
elif grep -q -- " -ub," <<<"$LLAMA_HELP"; then
  LLAMA_ARGS+=(-ub "$UBATCH_SIZE")
fi

echo "[INFO] llama CPU threads: $CPU_THREADS"
echo "[INFO] llama ctx/batch/ubatch: $CTX_SIZE/$BATCH_SIZE/$UBATCH_SIZE"
echo -e "\e[1;32m[INFO] stream window seconds: $STREAM_WINDOW_SECONDS\e[0m"
echo -e "\e[1;32m[INFO] infer every N chunks: $INFER_EVERY_N_CHUNKS\e[0m"

llama-server "${LLAMA_ARGS[@]}" \
  > >(tee -a "$LLAMA_LOG") \
  2> >(tee -a "$LLAMA_LOG" >&2) &
LLAMA_PID=$!

sleep 1
if ! kill -0 "$LLAMA_PID" 2>/dev/null; then
  echo "[ERROR] llama-server failed to start. See $LLAMA_LOG"
  exit 1
fi

echo "[INFO] starting uvicorn on 127.0.0.1:8001"
uvicorn server:app --host 127.0.0.1 --port 8001 --workers 1 >"$UVICORN_LOG" 2>&1 &
UVICORN_PID=$!

sleep 1
if ! kill -0 "$UVICORN_PID" 2>/dev/null; then
  echo "[ERROR] uvicorn failed to start. See $UVICORN_LOG"
  exit 1
fi

echo "[INFO] services are running"
echo "[INFO] llama-server PID: $LLAMA_PID"
echo "[INFO] uvicorn PID: $UVICORN_PID"
echo "[INFO] logs: $LLAMA_LOG"
echo "[INFO] logs: $UVICORN_LOG"
echo "[INFO] press Ctrl+C to stop both"
#echo "[INFO] === ASR streaming process started ==="
echo -e "\e[1;31m[INFO] === ASR streaming backend started ===\e[0m"

wait "$LLAMA_PID" "$UVICORN_PID"