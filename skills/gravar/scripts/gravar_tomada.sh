#!/usr/bin/env bash
# Grava uma tomada de câmera + microfone, com aquecimento da câmera e o instante do "valendo" anotado.
#
# Uso: gravar_tomada.sh NOME [SEGUNDOS=180] [--dir PASTA] [--camera /dev/video0] [--tamanho 1280x720] [--fps 30]
#                       [--ganho 0] [--aquecer 5] [--contagem 3] [--previa ARQ.ppm]
#      gravar_tomada.sh --parar [--dir PASTA]      encerra a gravação em curso naquela pasta
#
# Saída: PASTA/NOME-tN.mkv (H.264 crf 16 + FLAC mono 48 kHz; N sobe sozinho, nada é sobrescrito) e
#        PASTA/NOME-tN.inicio, com os segundos entre o começo do arquivo e o fim da contagem.
# Por que aquecer: há webcam que entrega o primeiro quadro e congela por alguns segundos. A gravação começa
# antes da contagem e o `aparar_tomada.py` corta no instante anotado, em vez de perder o começo da fala.
# Só Linux: câmera por V4L2 e microfone padrão do PipeWire (`pw-record`) ou do PulseAudio (`parec`).
# Linhas que o teleprompter lê: "aquecendo", "gravando em N...", "GRAVANDO -> arquivo", "pronto: ...", "FALHOU: ...".
set -uo pipefail

dir="."; cam="/dev/video0"; tam="1280x720"; fps=30; ganho=0; aquec=5; cont=3; previa=""; parar=0; pos=()
while [ $# -gt 0 ]; do
  case "$1" in
    --dir) dir="$2"; shift 2 ;;
    --camera) cam="$2"; shift 2 ;;
    --tamanho) tam="$2"; shift 2 ;;
    --fps) fps="$2"; shift 2 ;;
    --ganho) ganho="$2"; shift 2 ;;
    --aquecer) aquec="$2"; shift 2 ;;
    --contagem) cont="$2"; shift 2 ;;
    --previa) previa="$2"; shift 2 ;;
    --parar) parar=1; shift ;;
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) pos+=("$1"); shift ;;
  esac
done
pidf="$dir/.gravando.pid"

if [ "$parar" = 1 ]; then
  if [ -f "$pidf" ] && kill -INT "$(cat "$pidf")" 2>/dev/null; then echo "encerrando..."; else echo "nada gravando em $dir"; fi
  exit 0
fi

nome="${pos[0]:-}"; dur="${pos[1]:-180}"
[ -n "$nome" ] || { echo "uso: gravar_tomada.sh NOME [SEGUNDOS] [--dir PASTA] (veja --help)" >&2; exit 2; }
[ "$(uname -s)" = "Linux" ] || { echo "FALHOU: a gravação só funciona no Linux (V4L2 + PipeWire/PulseAudio)"; exit 1; }
command -v ffmpeg >/dev/null || { echo "FALHOU: ffmpeg não encontrado"; exit 1; }
[ -e "$cam" ] || { echo "FALHOU: câmera $cam não existe (liste com: v4l2-ctl --list-devices)"; exit 1; }
if command -v pw-record >/dev/null; then mic=(pw-record --rate 48000 --channels 1 --format s16 --latency 20ms -)
elif command -v parec >/dev/null; then mic=(parec --rate=48000 --channels=1 --format=s16le --latency-msec=20)
else echo "FALHOU: nem pw-record (PipeWire) nem parec (PulseAudio) encontrados"; exit 1; fi
mkdir -p "$dir"
if [ -f "$pidf" ] && kill -0 "$(cat "$pidf")" 2>/dev/null; then echo "FALHOU: já há uma gravação em curso em $dir (--parar encerra)"; exit 1; fi

n=1; while [ -e "$dir/${nome}-t${n}.mkv" ]; do n=$((n+1)); done
out="$dir/${nome}-t${n}.mkv"
prev=(); [ -n "$previa" ] && prev=(-map 0:v -vf "fps=8,scale=480:-2,hflip" -c:v ppm -f image2 -update 1 -atomic_writing 1 "$previa")
som() { local f="/usr/share/sounds/freedesktop/stereo/$1.oga"; [ -f "$f" ] || return 0
        if command -v pw-play >/dev/null; then pw-play "$f" 2>/dev/null; elif command -v paplay >/dev/null; then paplay "$f" 2>/dev/null; fi; }

t_ini=$(date +%s.%N); durtot=$(awk -v d="$dur" -v a="$aquec" -v c="$cont" 'BEGIN{print d+a+c}')
ffmpeg -hide_banner -loglevel error -y \
  -use_wallclock_as_timestamps 1 -f v4l2 -input_format mjpeg -video_size "$tam" -framerate "$fps" -thread_queue_size 1024 -i "$cam" \
  -f s16le -ar 48000 -ac 1 -thread_queue_size 1024 -i <("${mic[@]}" 2>/dev/null) \
  -map 0:v -map 1:a -t "$durtot" -c:v libx264 -preset veryfast -crf 16 -pix_fmt yuv420p -r "$fps" \
  -af "volume=${ganho}dB,alimiter=limit=0.8" -c:a flac "$out" "${prev[@]}" &
pid=$!; echo "$pid" > "$pidf"
trap 'kill -INT "$pid" 2>/dev/null' INT TERM

echo "aquecendo a câmera (${aquec}s)..."; sleep "$aquec"
i="$cont"; while [ "$i" -gt 0 ]; do echo "gravando em $i..."; som message & sleep 1; i=$((i-1)); done
awk -v a="$t_ini" -v b="$(date +%s.%N)" 'BEGIN{printf "%.2f\n", b-a}' > "${out%.mkv}.inicio"
echo "GRAVANDO -> $out (até ${dur}s)"
wait "$pid" 2>/dev/null || true; rm -f "$pidf"
pkill -P $$ -x pw-record 2>/dev/null || pkill -P $$ -x parec 2>/dev/null || true
som complete || true
if [ -s "$out" ]; then echo "pronto: $out ($(ffprobe -v error -show_entries format=duration -of csv=p=0 "$out" | cut -d. -f1)s)"
else rm -f "${out%.mkv}.inicio"; echo "FALHOU: nada foi gravado"; exit 1; fi
