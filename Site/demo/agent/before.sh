# go.sh LANG TAG : a fresh profile of the film copy, then the session, the main window and the Agent window recorded together
D=${BENCH:?the working folder of the recording}; L=$1; T=$2; P=$D/prof-$L-$T; SOCK=$D/a-$L.sock
[ -e "$P" ] && { echo "profile exists"; exit 1; }
stop() { for p in $(pgrep -f "remote-debugging-port=9333"); do kill $p 2>/dev/null; done; for i in $(seq 60); do pgrep -f "remote-debugging-port=9333" >/dev/null || break; sleep .5; done; }
start() { cd $D/app; FILM_PROFILE=$P BYTERIPPER_AGENT_SOCKET=$SOCK nohup node_modules/electron/dist/Electron.app/Contents/MacOS/Electron . --remote-debugging-port=9333 "--host-resolver-rules=MAP *.posthog.com 127.0.0.1:9" --lang=$L "$@" > $D/log.txt 2>&1 & 
  for i in $(seq 60); do curl -s http://127.0.0.1:9333/json >/dev/null && break; sleep .5; done; sleep 7; }
stop; start; cd $D; node set.mjs '{"AgentEditsAllowed":true,"AgentServiceEnabled":true,"AppTheme":"dark"}'; sleep 2
stop; start $D/Acer_board.bin $D/Acer_V1.20_clean.bin
cd $D; node before.mjs b-$L
