#!/usr/bin/env bash
# Testa a skill /gravar: leitura do roteiro de fala, gravador (ajuda, parada, erros), corte do aquecimento,
# casamento de palavras entre tomadas, o mixin Remapeada e a limpeza do vão do recorte (OpenCV, via uv).
# Uso: tests/gravar.sh                 (ffmpeg, python3 e uv; OpenCV e numpy chegam pelo uv run --with)
#      VE_TESTE_GUI=1 tests/gravar.sh  também abre o teleprompter sem tela (Qt offscreen; baixa o PySide6 na 1ª vez)
# A gravação de verdade (câmera e microfone) não é testada aqui: depende de hardware.
set -euo pipefail
# shellcheck source=tests/_plataforma.sh
. "$(dirname "$0")/_plataforma.sh"
ROOT="$(caminho "$(cd "$(dirname "$0")/.." && pwd)")"
G="$ROOT/skills/gravar/scripts"
T="$(tmpdir)"; trap 'rm -rf "$T" || true' EXIT
cd "$T"
pass() { printf '  \033[32m✔\033[0m %s\n' "$1"; }
export VE_PKG_DIR="$ROOT"

# ---------------------------------------------------------------- roteiro de fala
cat > falas.md <<'MD'
# Roteiro de exemplo
Notas gerais do vídeo.

## Abertura (ao vivo)
Direção: olhar para a câmera.
**FALAS**
1. Olá, hoje eu mostro o **painel novo** (sorrindo). [pausa 2]
2. (sem fala) [pausa 4: clique no botão]

## Encerramento
Obrigado por assistir.

Até a próxima.
MD
python3 "$G/roteiro.py" falas.md > lista.txt
grep -q "1. Abertura (ao vivo): 2 falas, 7 palavras, ~9 s" lista.txt && grep -q "2. Encerramento: 2 falas, 6 palavras" lista.txt
python3 "$G/roteiro.py" falas.md --parte abert --json > p1.json
python3 "$G/roteiro.py" falas.md --parte 2 --json > p2.json
python3 - <<'PY'
import json
p = json.load(open("p1.json"))
assert p["indice"] == 1 and p["titulo"] == "Abertura (ao vivo)" and p["n_palavras"] == 7 and p["pausas_s"] == 6, p
f1, f2 = p["falas"]
est = dict((w, e) for w, e in f1["palavras"])
assert est["painel"] == "b" and est["novo"] == "b" and est["(sorrindo)"] == "d" and est["hoje"] == "n", est
assert f1["pausa"] == [2.0, "em silêncio, olhando para a câmera"] and f2["pausa"] == [4.0, "clique no botão"], (f1["pausa"], f2["pausa"])
assert not any("pausa" in w for w, _ in f1["palavras"])            # a marcação não vira texto falado
q = json.load(open("p2.json"))
assert [f["texto"] for f in q["falas"]] == ["Obrigado por assistir.", "Até a próxima."], q   # sem itens numerados: uma fala por parágrafo
PY
if python3 "$G/roteiro.py" falas.md --parte 9 >/dev/null 2>erro.txt; then echo "parte inexistente deveria falhar"; exit 1; fi
grep -q "Abertura (ao vivo)" erro.txt
pass "roteiro.py: partes, falas numeradas e por parágrafo, obrigatória, dica, pausa com gesto, parte inexistente"

# ---------------------------------------------------------------- gravador: o que dá para conferir sem câmera
bash "$G/gravar_tomada.sh" --help | grep -q "gravar_tomada.sh NOME"
bash "$G/gravar_tomada.sh" --parar --dir "$T" | grep -q "nada gravando"
if bash "$G/gravar_tomada.sh" >/dev/null 2>&1; then echo "sem nome deveria falhar"; exit 1; fi
if [[ "$(uname -s)" == "Linux" ]]; then
  if bash "$G/gravar_tomada.sh" t --dir "$T" --camera /dev/nao-existe > grav.txt 2>&1; then echo "câmera inexistente deveria falhar"; exit 1; fi
  grep -q "^FALHOU: câmera" grav.txt && [[ ! -e t-t1.mkv ]]
fi
pass "gravar_tomada.sh: ajuda, --parar sem gravação, falta de nome e de câmera"

# ---------------------------------------------------------------- corte do aquecimento
ffmpeg -v error -y -f lavfi -i "testsrc2=size=320x180:rate=30:duration=6" -f lavfi -i "sine=f=440:d=6" -c:v libx264 -pix_fmt yuv420p -c:a flac tomada-t1.mkv
echo "2.50" > tomada-t1.inicio
python3 "$G/aparar_tomada.py" tomada-t1.mkv > ap.txt
python3 "$G/aparar_tomada.py" tomada-t1.mkv fim.mkv --inicio 1.0 --margem 0 --fim 3.0 >/dev/null
python3 - <<'PY'
import subprocess
def dur(f): return float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", f], capture_output=True, text=True).stdout)
assert abs(dur("tomada-t1_c.mkv") - 3.8) < 0.12, dur("tomada-t1_c.mkv")     # 6 - (2,5 - 0,3)
assert abs(dur("fim.mkv") - 2.0) < 0.12, dur("fim.mkv")
assert abs(dur("tomada-t1.mkv") - 6.0) < 0.12                               # a entrada não muda
PY
grep -q "cortados 2.20 s" ap.txt
if python3 "$G/aparar_tomada.py" fim.mkv >/dev/null 2>&1; then echo "sem .inicio deveria falhar"; exit 1; fi
pass "aparar_tomada.py: corta no .inicio menos a margem, --inicio/--fim, entrada intacta"

# ---------------------------------------------------------------- casar tomadas e Remapeada
python3 - <<'PY'
import json
def tr(itens):   # [(palavra, início)]
    return {"segments": [{"start": itens[0][1], "end": itens[-1][1] + 0.3, "text": " ".join(w for w, _ in itens),
                          "words": [{"word": " " + w, "start": s, "end": s + 0.3} for w, s in itens]}]}
antiga = [("O", 0.5), ("painel", 1.0), ("novo", 2.0), ("abre", 3.0), ("em", 4.0), ("dois", 4.5), ("segundos.", 5.0), ("Depois,", 7.0), ("ele", 8.0), ("salva", 9.0), ("tudo.", 10.0)]
# a nova fala mais devagar, troca "dois" por "três", acrescenta uma frase no meio e tem uma pausa longa antes de "Depois"
nova = [("O", 0.4), ("painel", 1.2), ("novo", 2.6), ("abre", 4.0), ("em", 5.2), ("três", 5.8), ("segundos.", 6.4), ("Sem", 7.2), ("espera.", 7.8),
        ("Depois,", 12.0), ("ele", 13.2), ("salva", 14.4), ("tudo.", 15.6)]
json.dump(tr(antiga), open("antiga.transcript.json", "w")); json.dump(tr(nova), open("nova.transcript.json", "w"))
PY
python3 "$ROOT/scripts/casar_tomadas.py" antiga.transcript.json nova.transcript.json --out mapa.json 2> resumo.txt
python3 "$ROOT/scripts/casar_tomadas.py" antiga.transcript.json nova.transcript.json --cortar-pausas 2 --out mapa_corte.json 2>/dev/null
python3 - "$ROOT" <<'PY'
import ast, json, sys
m = json.load(open("mapa.json"))
assert m["casadas"] == 10 and m["sem_par"] == ["dois"] and [w for w, _ in m["novas"]] == ["três", "Sem", "espera."], m
mp = [tuple(p) for p in m["mapa"]]
assert mp[0] == (0.0, 0.0) and mp == sorted(mp) and all(b1 > b0 for (_, b0), (_, b1) in zip(mp, mp[1:])), mp
assert (0.5, 0.4) in mp and (1.0, 1.2) not in mp and (3.0, 4.0) in mp and (9.0, 14.4) in mp and mp[-1] == (10.3, 15.9), mp   # 1,0 cai a menos de --passo da âncora anterior
c = json.load(open("mapa_corte.json"))        # a pausa de 3,9 s antes de "Depois" sai: o vídeo montado fica mais curto
assert c["manter"] == [[0.1, 8.4], [11.7, 16.65]] and abs(c["dur_nova"] - 13.25) < 0.01, c
assert [9.0, round(8.3 + 14.4 - 11.7, 2)] in c["mapa"], c["mapa"]
# Remapeada: só a classe, sem importar o Manim
fonte = open(sys.argv[1] + "/skills/videoaula/templates/base_cenas.py", encoding="utf-8").read()
cls = next(n for n in ast.parse(fonte).body if isinstance(n, ast.ClassDef) and n.name == "Remapeada")
ns = {}; exec(compile(ast.Module([cls], []), "base", "exec"), ns)
class Base:
    def __init__(self): self.visto = []
    def at(self, t): self.visto.append(round(t, 3))
class Cena(ns["Remapeada"], Base): MAPA = ns["Remapeada"].ler("mapa.json")
x = Cena(); x.at(1.0); x.at(2.5); x.at(9.0); x.at(12.0); x.novo(20.0)
assert x.visto == [1.133, 3.3, 14.4, 17.6, 20.0], x.visto        # entre âncoras interpola; depois do fim segue com inclinação 1
PY
grep -q "10 de 11 palavras" resumo.txt
python3 - <<'PY'
import json
json.dump({"segments": [{"start": 0, "end": 3, "text": "x", "words": [{"word": w, "start": i, "end": i + 0.3} for i, w in enumerate("isto é outro texto completamente diferente".split())]}]}, open("outra.transcript.json", "w"))
PY
set +e; python3 "$ROOT/scripts/casar_tomadas.py" antiga.transcript.json outra.transcript.json --out x.json 2>/dev/null; rc=$?; set -e
[[ $rc -eq 3 ]]
pass "casar_tomadas.py: âncoras por palavra, palavra trocada e frase nova, pausa cortada, texto diferente (código 3); Remapeada"

# ---------------------------------------------------------------- limpeza de áudio pronta
ffmpeg -v error -y -f lavfi -i "sine=f=300:d=4" -af "volume='if(lt(mod(t,2),1),0.5,0.002)':eval=frame" voz.wav
python3 "$ROOT/scripts/normalizar_audio.py" voz.wav limpa.wav --alvo -16 --limpar voz | grep -q "^ok"
if python3 "$ROOT/scripts/normalizar_audio.py" voz.wav x.wav --limpar voz --filtro "highpass=f=80" >/dev/null 2>&1; then echo "--limpar com --filtro deveria falhar"; exit 1; fi
pass "normalizar_audio.py --limpar voz (cadeia pronta; recusa junto com --filtro)"

# ---------------------------------------------------------------- vão do recorte (OpenCV)
if command -v uv >/dev/null; then
  CV=(uv run --quiet --with opencv-python-headless --with numpy python)
  "${CV[@]}" - <<'PY'
import cv2, numpy as np
W, H, c = 640, 360, (320, 120)
parede, pele, arco, azul = (225, 225, 225), (120, 150, 215), (30, 30, 30), (160, 60, 10)      # BGR
orig = np.full((H, W, 3), parede, np.uint8)
cv2.circle(orig, c, 85, arco, -1); cv2.circle(orig, c, 75, parede, -1); cv2.circle(orig, c, 60, pele, -1)   # arco, vão com parede, cabeça
cv2.circle(orig, c, 7, (235, 235, 235), -1)                                                    # brilho na testa, longe da borda
alfa = np.zeros((H, W), np.uint8); cv2.circle(alfa, c, 85, 255, -1)                            # o recorte tomou o vão como pessoa
fundo = np.full((H, W, 3), azul, np.uint8)
comp = np.where(alfa[..., None] > 0, orig, fundo)
for n, im in (("orig", orig), ("alfa", alfa), ("comp", comp), ("fundo", fundo)): cv2.imwrite(n + ".png", im)
PY
  for n in orig comp; do ffmpeg -v error -y -loop 1 -i $n.png -t 1 -r 30 -c:v libx264 -crf 10 -pix_fmt yuv420p "$([[ $n == orig ]] && echo orig.mp4 || echo base.mp4)"; done
  ffmpeg -v error -y -loop 1 -i alfa.png -t 1 -r 30 -c:v libx264 -crf 10 -pix_fmt yuv420p base_alpha.mp4
  "${CV[@]}" "$ROOT/skills/videoaula/scripts/matte_vao.py" orig.mp4 0 base fundo.png limpo.mp4 --conferir 0.5 folha.png | grep -q "px trocados"
  [[ -s folha.png && ! -e limpo.mp4 ]]
  "${CV[@]}" "$ROOT/skills/videoaula/scripts/matte_vao.py" orig.mp4 0 base fundo.png limpo.mp4 | grep -q "30 quadros"
  ffmpeg -v error -y -ss 0.5 -i limpo.mp4 -frames:v 1 limpo.png
  "${CV[@]}" - <<'PY'
import cv2
o, antes = cv2.imread("limpo.png"), cv2.imread("comp.png")
def perto(p, cor, tol=40): return all(abs(int(a) - b) <= tol for a, b in zip(p, cor))
azul, pele, parede = (160, 60, 10), (120, 150, 215), (225, 225, 225)
assert perto(antes[53, 320], parede) and perto(o[53, 320], azul), o[53, 320]        # o vão acima da cabeça virou fundo
assert perto(o[120, 253], azul) and perto(o[120, 387], azul), (o[120, 253], o[120, 387])   # e dos dois lados
assert perto(o[95, 320], pele) and perto(o[140, 300], pele), o[95, 320]             # a cabeça fica
assert not perto(o[120, 320], azul), o[120, 320]                                    # o brilho da testa não vira buraco
assert perto(o[40, 320], (30, 30, 30), 45)                                          # o arco continua lá
assert perto(o[190, 320], parede)                                                  # abaixo da faixa (--faixa 0.42) nada muda
PY
  pass "matte_vao.py: vão vira fundo, cabeça, arco e brilho ficam; --conferir não grava o vídeo"
else
  echo "  - uv ausente: matte_vao.py pulado"
fi

# ---------------------------------------------------------------- teleprompter sem tela (opcional)
if [[ "${VE_TESTE_GUI:-}" == "1" ]]; then
  QT_QPA_PLATFORM=offscreen uv run --quiet --with PySide6 python "$G/teleprompter.py" falas.md --parte 1 --ensaio --sem-camera --teste 2 --foto tp.png > tp.txt
  grep -q "falas: 2 palavras: 7" tp.txt && grep -q "pausas: 2" tp.txt && [[ -s tp.png ]]
  pass "teleprompter.py: abre em ensaio, monta as linhas e as pausas (Qt offscreen)"
fi
echo "gravar ok"
