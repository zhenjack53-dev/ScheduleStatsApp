#!/usr/bin/env bash
cd "$(dirname "$0")/MacPreview"
python3 server.py &
SERVER_PID=$!
sleep 1
open "http://127.0.0.1:8787"
echo "橙月 Mac 预览运行中 (PID $SERVER_PID)，按 Ctrl+C 停止服务。"
wait $SERVER_PID
