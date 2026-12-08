#!/usr/bin/env bash
# Teste de fumaça: gera um vídeo sintético e roda os scripts que não dependem de modelos de IA.
# Uso: tests/smoke.sh        (só precisa de ffmpeg e python3)
set -euo pipefail
# shellcheck source=tests/_plataforma.sh
. "$(dirname "$0")/_plataforma.sh"
ROOT="$(caminho "$(cd "$(dirname "$0")/.." && pwd)")"
S="$ROOT/scripts"
T="$(tmpdir)"; trap 'rm -rf "$T" || true' EXIT
cd "$T"
pass() { printf '  \033[32m✔\033[0m %s\n' "$1"; }

# 12 s: vídeo de teste + áudio com 4 "falas" (tom) separadas por silêncio
ffmpeg -v error -y -f lavfi -i "testsrc2=size=1080x1920:rate=30:duration=12" \
  -f lavfi -i "sine=f=300:d=12" \
  -af "volume='if(lt(mod(t,3),2),1,0)':eval=frame" -shortest \
  -c:v libx264 -pix_fmt yuv420p -c:a aac in.mp4
pass "vídeo sintético"

# takes.py com transcrição falsa: a fala 2 foi repetida (a 1ª tentativa deve cair)
cat > in.transcript.json <<'JSON'
{"source":"in.mp4","language":"pt","duration":12.0,"segments":[
 {"start":0.0,"end":2.0,"text":"Olá, hoje vou mostrar o plugin.","avg_logprob":-0.2},
 {"start":3.0,"end":5.0,"text":"Ele corta o vídeo sozi","avg_logprob":-0.3},
 {"start":6.0,"end":8.0,"text":"Ele corta o vídeo sozinho em segundos.","avg_logprob":-0.2},
 {"start":9.0,"end":11.0,"text":"Valeu e até a próxima.","avg_logprob":-0.2}]}
JSON
python3 "$S/takes.py" in.transcript.json >/dev/null
python3 - <<'PY'
import json
d = json.load(open("in.takes.json"))
assert len(d["dropped"]) == 1 and d["dropped"][0]["start"] == 3.0, d
assert len(d["keep"]) == 3, d
PY
pass "takes.py descarta a tomada repetida"

bash "$S/render_spans.sh" in.mp4 in.takes.json out_tomada.mp4 >/dev/null
DUR=$(ffprobe -v error -show_entries format=duration -of csv=p=0 out_tomada.mp4)
python3 -c "d=$DUR; assert 6.0 < d < 7.0, d"
pass "render_spans.sh monta os trechos (${DUR}s)"

cat > textos.json <<'JSON'
[{"text":"TÍTULO","start":0.2,"end":2.5,"style":"titulo","anim":"pop"},
 {"text":"Nome\\NCargo","start":3,"end":5,"style":"lower","anim":"slide"},
 {"text":"DESTAQUE","start":6,"end":7,"style":"destaque","anim":"fade"}]
JSON
python3 "$S/lettering_ass.py" out_tomada.mp4 textos.json --burn out_lettering.mp4 >/dev/null
grep -q "Dialogue" textos.ass && test -s out_lettering.mp4
pass "lettering_ass.py gera ASS e queima (sem drawtext)"

cat > pal.transcript.json <<'JSON'
{"segments":[{"start":0.2,"end":2.0,"text":"Você já tem o Python instalado.","words":[
 {"start":0.2,"end":0.5,"word":" Você"},{"start":0.5,"end":0.7,"word":" já"},{"start":0.7,"end":0.9,"word":" tem"},
 {"start":0.9,"end":1.0,"word":" o"},{"start":1.0,"end":1.5,"word":" Paiton"},{"start":1.5,"end":2.0,"word":" instalado."}]},
 {"start":3.0,"end":5.3,"text":"Agora vamos começar de verdade hoje.","words":[
 {"start":3.0,"end":3.4,"word":" Agora"},{"start":3.4,"end":3.7,"word":" vamos"},{"start":3.7,"end":4.3,"word":" começar"},
 {"start":4.3,"end":4.4,"word":" de"},{"start":4.4,"end":4.9,"word":" verdade"},{"start":4.9,"end":5.3,"word":" hoje."}]}]}
JSON
echo '{"Paiton": "Python"}' > corr.json
python3 "$S/legenda_palavra.py" in.mp4 pal.transcript.json --janela 1.4 --correcoes corr.json --burn out_palavra.mp4 >/dev/null
python3 - <<'PY'
ass = open("pal.palavra.ass", encoding="utf-8").read()
d = [l for l in ass.splitlines() if l.startswith("Dialogue")]
# 5 palavras fecham a 1ª página e "instalado." ficaria só: o equilíbrio puxa "Python" para ela; a pausa de 1 s fecha; a janela de 1,4 s corta antes de "verdade"
assert len(d) == 4, d
assert "Python" in d[1] and "Paiton" not in ass, d[1]
assert d[0].startswith("Dialogue: 0,0:00:00.20,0:00:01.00,") and d[1].startswith("Dialogue: 0,0:00:01.00,0:00:02.25,"), (d[0][:40], d[1][:40])
assert d[0].count("\\t(") == 7 and "&H0015CCFA&" in d[0], d[0]            # 1ª palavra só sai; as outras 3 entram e saem
assert "PlayResX: 1080" in ass and "pos(540,1305)" in d[0], "vertical: legenda a 68 % da altura"
pags = open("pal.palavra.paginas.txt", encoding="utf-8").read().splitlines()
assert len(pags) == 4 and pags[0].endswith("Você já tem o") and pags[1].endswith("Python instalado.") and pags[-1].endswith("verdade hoje."), pags
PY
test -s out_palavra.mp4
python3 "$S/legenda_palavra.py" in.mp4 pal.transcript.json --modo preenche --caixa --ass k.ass >/dev/null
grep -q '\\k' k.ass && grep -q "^Style: Palavra,Montserrat,96,&H0015CCFA&,&H00FFFFFF&,&H90000000,&H90000000,1,0,0,0,100,100,0,0,3," k.ass
python3 "$S/legenda_palavra.py" in.mp4 pal.transcript.json --espaco-largo --ass el.ass >/dev/null
grep -q '\\h {' el.ass && ! grep -q '\\h {' k.ass
python3 - "$ROOT/skills/video-docs/scripts" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import pronuncia
g = {"log": "lógui", ".bak": "ponto béqui", "deploy": "diplói"}
assert pronuncia.apply("Um dia de log no arquivo .log e no .bak. Deploy feito.", g) == \
    "Um dia de lógui no arquivo .log e no ponto béqui. diplói feito.", pronuncia.apply("Um dia de log no arquivo .log e no .bak. Deploy feito.", g)
PY
python3 "$ROOT/tests/grafia_legenda.py" >/dev/null
pass "grafia original na legenda: termo do glossário de 1 -> N e N -> 1 palavras faladas, repetido na cena"
pass "legenda_palavra.py: páginas por janela/pausa/nº de palavras, órfã equilibrada, destaque por palavra, correções, karaokê, caixa e espaço largo; glossário não troca extensão de arquivo"

bash "$S/proof.sh" out_lettering.mp4 8 >/dev/null
test -s out_lettering.proof.jpg && test -s out_lettering.preview.mp4 && grep -q "quadros da folha" out_lettering.proof.txt
pass "proof.sh gera folha de contato, preview e relatório"

# gate de pico real da prova e normalização pelo núcleo
ffmpeg -v error -y -i out_tomada.mp4 -af "volume=24dB" -c:v copy -c:a aac quente.mp4
if bash "$S/proof.sh" quente.mp4 4 >/dev/null 2>&1; then echo "proof devia sair com 3"; exit 1; fi
grep -q "PICO ACIMA DO LIMITE" quente.proof.txt
PROVA_SEM_GATE=1 bash "$S/proof.sh" quente.mp4 4 >/dev/null 2>&1
python3 "$S/normalizar_audio.py" quente.mp4 frio.mp4 --alvo -14 >/dev/null
bash "$S/proof.sh" frio.mp4 4 >/dev/null
grep -q "Input True Peak" frio.proof.txt && ! grep -q "PICO ACIMA" frio.proof.txt
python3 "$S/normalizar_audio.py" frio.mp4 --medir | python3 -c "import json,sys; d=json.load(sys.stdin); assert -15.5 < d['I'] < -12.5 and d['TP'] <= -1.0, d"
pass "proof.sh reprova pico > -1 dBTP (código 3); normalizar_audio.py conserta (-14 LUFS, vídeo copiado)"

# vídeo sem áudio + keep vazio
ffmpeg -v error -y -f lavfi -i "testsrc2=size=320x180:rate=30:duration=3" -c:v libx264 -pix_fmt yuv420p mudo.mp4
echo '{"keep":[[0,1],[2,3]]}' > k.json && bash "$S/render_spans.sh" mudo.mp4 k.json mudo_out.mp4 >/dev/null && test -s mudo_out.mp4
echo '{"keep":[]}' > k0.json && ! bash "$S/render_spans.sh" mudo.mp4 k0.json x.mp4 >/dev/null 2>&1
pass "render_spans.sh: sem áudio funciona, keep vazio aborta"

# render_spans.sh mantém a taxa de quadros (o concat sem `fps` gravava 25 fps no ffmpeg 7)
test "$(ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 out_tomada.mp4 | tr -d ',')" == "30/1"
test "$(ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 mudo_out.mp4 | tr -d ',')" == "30/1"
pass "render_spans.sh mantém a taxa de quadros da entrada"

# render_spans.sh não descasa som e imagem: um clarão e um bipe no mesmo instante da entrada (2,5 s) continuam
# juntos na saída, com trechos que começam fora da borda do quadro (o som entrava até 1 quadro atrasado).
ffmpeg -hide_banner -loglevel error -y -f lavfi -i "color=black:s=64x64:r=30000/1001:d=4" -f lavfi -i "sine=frequency=1000:sample_rate=48000:duration=4" \
  -vf "drawbox=c=white:t=fill:enable='gte(t,2.5)'" -af "volume=enable='lt(t,2.5)':volume=0" -c:v libx264 -crf 12 -c:a aac sinc.mp4
echo '{"keep":[[0.01,1.0],[1.31,1.9],[2.02,3.5]]}' > sinc.json && bash "$S/render_spans.sh" sinc.mp4 sinc.json sinc_out.mp4 >/dev/null
python3 - <<'PY'
import array, subprocess
def onde(video):
    v = subprocess.run(["ffmpeg", "-v", "error", "-i", video, "-vf", "scale=4:4,format=gray", "-f", "rawvideo", "-"], capture_output=True, check=True).stdout
    a = array.array("h", subprocess.run(["ffmpeg", "-v", "error", "-i", video, "-ac", "1", "-ar", "48000", "-f", "s16le", "-"], capture_output=True, check=True).stdout)
    claro = next(i for i in range(len(v) // 16) if v[i * 16] > 128) * 1001 / 30000
    bipe = next(i for i, x in enumerate(a) if abs(x) > 3000) / 48000
    return claro, bipe
c0, b0 = onde("sinc.mp4")
c1, b1 = onde("sinc_out.mp4")
assert abs((b1 - c1) - (b0 - c0)) < 0.008, (c0, b0, c1, b1)
PY
pass "render_spans.sh mantém som e imagem juntos depois de cada corte"

# camera.py (plano: só biblioteca padrão). Cortes do in.takes.json no vídeo montado: quadros 63 e 128.
echo '[{"t":1.0,"forca":0.08,"texto":"plugin"},{"t":2.1}]' > punches.json
python3 "$S/camera.py" out_tomada.mp4 --cortes in.takes.json --punches punches.json > cam.txt
grep -q "p02 em 2.10s cai a menos de 0,3 s do corte" cam.txt && ! grep -q "soma" cam.txt
python3 - "$S" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[1])
import camera
d = json.load(open("out_tomada.camera.json"))
assert [round(p["inicio"] * 30) for p in d["planos"]] == [0, 63, 128], d["planos"]
assert [p["plano"] for p in d["planos"]] == ["aberto", "fechado", "aberto"] and d["planos"][1]["escala"] == 1.18
assert [(e["tipo"], e["forca"]) for e in d["eventos"]] == [("punch", "forte"), ("corte", "leve"), ("punch", "media"), ("corte", "leve")], d["eventos"]
assert camera.camera_em(d, 0.0) == (1.0, 0.0, 0.0)
z, x0, y0 = camera.camera_em(d, 63 / 30)                      # primeiro quadro do plano fechado, com o resto do punch p02
assert abs(z - 1.18) < 0.02 and abs(x0 + 0.5 / z - 0.5) < 1e-6 and 0 <= y0 <= 1 - 1 / z, (z, x0, y0)
assert camera.camera_em(d, 62 / 30)[0] < 1.03                 # o quadro anterior ainda é do plano aberto
zp = camera.camera_em(d, 1.0 + camera.ATAQUE_PUNCH)[0]        # topo do punch p01: +8% sobre o plano aberto
assert 1.08 < zp < 1.10 and camera.camera_em(d, 1.6)[0] < 1.02, zp
# duas etapas: um v1 do auto-editor que tira os quadros 40–55 e 100–110 da saída da tomada
json.dump({"chunks": [[0, 40, 1], [40, 55, 99999], [55, 100, 1], [100, 110, 99999], [110, 193, 1]]}, open("c.v1.json", "w"))
m = [camera.mapa("in.takes.json", 30.0), camera.mapa("c.v1.json", 30.0)]
assert camera.cortes_em_quadros(m, 168) == [40, 48, 85, 103], camera.cortes_em_quadros(m, 168)
PY
! python3 "$S/camera.py" out_tomada.mp4 2>/dev/null && ! python3 "$S/camera.py" out_tomada.mp4 --cortes in.transcript.json 2>/dev/null
pass "camera.py: quadro de cada corte (uma e duas etapas), planos alternados, punch, eventos e avisos"

# efeitos.py: o pico de cada som cai no evento (medido no áudio mixado, sobre base muda)
ffmpeg -v error -y -i out_tomada.mp4 -f lavfi -i "anullsrc=r=48000:cl=stereo" -map 0:v -map 1:a -shortest -c:v copy -c:a aac cam_mudo.mp4
echo '[{"t":5.6,"som":"riser","forca":"leve"},{"t":5.9,"som":"nada"},{"t":99,"som":"pop"}]' > sons.json
python3 "$S/efeitos.py" cam_mudo.mp4 --eventos out_tomada.camera.json --eventos textos.json --eventos sons.json --out fx.sfx.json > fx.txt
python3 "$S/efeitos.py" cam_mudo.mp4 --aplicar fx.sfx.json fx.mp4 >/dev/null
ffmpeg -v error -y -i fx.mp4 -ac 1 -ar 48000 -c:a pcm_s16le fx.wav
python3 - <<'PY'
import array, json, wave
d = json.load(open("fx.sfx.json"))
it = {(x["som"], x["t"]): x for x in d["itens"]}
assert d["voz_medida"] is False and d["voz_lufs"] == -16.0, d["voz_lufs"]
assert sorted(p["motivo"].split(" ")[0] for p in d["pulados"]) == ["a", "fora", "som"], d["pulados"]   # intervalo, fora do vídeo, som inexistente
w = wave.open("fx.wav"); a = array.array("h"); a.frombytes(w.readframes(w.getnframes()))
env = [sum(map(abs, a[i:i + 480])) for i in range(0, len(a), 480)]
def pico(t, antes=0.15, depois=0.15):
    i0, i1 = int((t - antes) * 100), int((t + depois) * 100)
    return (i0 + env[i0:i1].index(max(env[i0:i1])) + 0.5) / 100
for som, t in (("impacto", 1.0), ("whoosh", round(128 / 30, 3)), ("riser", 5.6)):
    assert (som, t) in it, (som, t, list(it))
    assert abs(pico(t) - t) <= 0.02, (som, t, pico(t))
assert it[("whoosh", round(128 / 30, 3))]["inicio"] < 128 / 30 - 0.2          # o whoosh começa antes do corte
assert max(env[int(2.75 * 100):int(2.98 * 100)]) < 0.05 * max(env[300:310]) and pico(3.0, 0.0, 0.05) < 3.03   # o pop começa no evento
PY
test "$(ffprobe -v error -count_packets -select_streams v:0 -show_entries stream=nb_read_packets -of csv=p=0 fx.mp4 | tr -d ',')" == \
     "$(ffprobe -v error -count_packets -select_streams v:0 -show_entries stream=nb_read_packets -of csv=p=0 cam_mudo.mp4 | tr -d ',')"
! python3 "$S/efeitos.py" cam_mudo.mp4 2>/dev/null
pass "efeitos.py: pico do whoosh, do impacto e do riser no evento; pop começa nele; eventos sem som com motivo; vídeo copiado"

# efeitos.py --palavras: "quando" no lugar de "t" (palavra, expressão, ocorrência, fim, deslocamento, palavra ausente)
cat > fala.json <<'JSON'
[{"t":0.5,"d":0.3,"w":"Olha"},{"t":1.0,"d":0.4,"w":"só:"},{"t":2.0,"d":0.5,"w":"Ação!"},{"t":3.0,"d":0.2,"w":"na"},
 {"t":3.2,"d":0.3,"w":"ordem"},{"t":3.5,"d":0.4,"w":"certa,"},{"t":4.5,"d":0.5,"w":"acao"}]
JSON
cat > quando.json <<'JSON'
[{"quando":"acao","som":"pop"},{"quando":"AÇÃO","n":2,"som":"pop"},{"quando":"na ordem certa","no_fim":true,"som":"ding"},
 {"quando":"olha","desloca":0.25,"som":"clique"},{"quando":"blender","som":"pop"},{"quando":"acao","n":3,"som":"pop"}]
JSON
python3 "$S/efeitos.py" cam_mudo.mp4 --eventos quando.json --palavras fala.json --out q.sfx.json > q.txt || { cat q.txt; exit 1; }
python3 - <<'PY'
import json
d = json.load(open("q.sfx.json", encoding="utf-8"))
assert [(x["som"], x["t"]) for x in d["itens"]] == [("clique", 0.75), ("pop", 2.0), ("ding", 3.9), ("pop", 4.5)], d["itens"]
assert d["itens"][1]["origem"] == '"acao"' and d["itens"][3]["origem"].startswith('"A'), d["itens"]
m = sorted(p["motivo"] for p in d["pulados"])
assert len(m) == 2 and "blender" in m[0] and "2 ocorr" in m[1], m
PY
# o mesmo mapa no formato do transcribe.py / montar_cenas.py
python3 - <<'PY'
import json
ps = json.load(open("fala.json", encoding="utf-8"))
json.dump({"segments": [{"words": [{"start": p["t"], "end": p["t"] + p["d"], "word": p["w"]} for p in ps]}]}, open("fala.transcript.json", "w", encoding="utf-8"))
PY
python3 "$S/efeitos.py" cam_mudo.mp4 --eventos quando.json --palavras fala.transcript.json --out q2.sfx.json >/dev/null
python3 -c "
import json
a, b = (json.load(open(f, encoding='utf-8'))['itens'] for f in ('q.sfx.json', 'q2.sfx.json'))
assert [(x['t'], x['som']) for x in a] == [(x['t'], x['som']) for x in b]"
! python3 "$S/efeitos.py" cam_mudo.mp4 --eventos quando.json --out q3.sfx.json 2>/dev/null     # "quando" sem --palavras
pass "efeitos.py --palavras: som na palavra falada (ocorrência, expressão, fim, deslocamento), palavra ausente com motivo"

# rotação de celular: lettering deve usar 1080x1920 exibido
ffmpeg -v error -y -f lavfi -i "testsrc2=size=1920x1080:rate=30:duration=1" -c:v libx264 -pix_fmt yuv420p -display_rotation 90 rot.mp4 2>/dev/null \
  || ffmpeg -v error -y -f lavfi -i "testsrc2=size=1920x1080:rate=30:duration=1" -c:v libx264 -pix_fmt yuv420p -metadata:s:v rotate=90 rot.mp4
echo '[{"text":"X","start":0,"end":1}]' > r.json && python3 "$S/lettering_ass.py" rot.mp4 r.json >/dev/null
grep -q "PlayResX: 1080" r.ass && grep -q "PlayResY: 1920" r.ass
pass "lettering_ass.py respeita a rotação do vídeo"

# takes.py com transcrição vazia aborta com mensagem
echo '{"segments":[]}' > vazio.transcript.json && ! python3 "$S/takes.py" vazio.transcript.json >/dev/null 2>&1
pass "takes.py aborta em transcrição vazia"

# highlights.py e checklist_ass.py com transcrição sintética (palavras com tempo)
python3 - <<'PY'
import json
segs=[]
def seg(t0,text):
    ws=text.split(); cur=t0; wl=[]
    for w in ws:
        wl.append({"start":round(cur,2),"end":round(cur+0.3,2),"word":" "+w}); cur+=0.35
    segs.append({"start":t0,"end":round(cur,2),"text":text,"words":wl,"avg_logprob":-0.2})
seg(0.5,"Olá, hoje vou mostrar três coisas importantes sobre containers.")
seg(3.5,"Primeiro, o backup é diário e automático.")
seg(6.0,"Segundo, o monitoramento roda vinte e quatro por sete.")
seg(8.8,"Terceiro, rollback em um clique.")
json.dump({"duration":12,"segments":segs},open("hl.transcript.json","w"),ensure_ascii=False)
json.dump([{"text":"Backup diário","trigger":"backup"},{"text":"Monitoramento","trigger":"monitoramento"},{"text":"Sem gatilho","trigger":"xyzqq"}],open("itens.json","w"),ensure_ascii=False)
PY
python3 "$S/highlights.py" hl.transcript.json --target 6 --keywords "backup,rollback" --min-block 2 >/dev/null
python3 -c "import json; k=json.load(open('hl.highlights.json'))['keep']; assert 1 <= len(k) <= 3 and sum(e-s for s,e in k) <= 6.5, k"
python3 "$S/highlights.py" hl.transcript.json --reels 2 --reel-len 4 --min-block 2 --out r.json >/dev/null
python3 -c "import json; k=json.load(open('r.json'))['keep']; assert len(k)==2 and all(abs((e-s)-4)<0.05 for s,e in k), k"
pass "highlights.py: corte por alvo e modo reels"

# backbone.py: arco em 7 etapas. Fala sintética com as sete, com o método gravado antes da causa
python3 - <<'PY'
import json
segs = []
def seg(t0, text):
    segs.append({"start": t0, "end": round(t0 + len(text.split()) * 0.35, 2), "text": text})
seg(0.5, "O problema é que todo vídeo longo perde gente no meio, e isso frustra quem grava.")
seg(8.0, "Você já gravou uma aula inteira e viu a retenção cair pela metade, comigo foi igual.")
seg(16.0, "Primeiro passo, corte as pausas. Segundo, legenda. Em seguida, um gancho no começo.")
seg(24.0, "Isso acontece porque a pesquisa mostra que a atenção cai depois de oito segundos.")
seg(32.0, "A solução é editar pensando no arco, e funciona porque cada trecho responde uma pergunta.")
seg(40.0, "Um aluno fez isso e o resultado foi dobrar o alcance, você consegue também.")
seg(48.0, "Resumindo, então é isso, compartilhe e até a próxima.")
json.dump({"duration": 54, "segments": segs}, open("arco.transcript.json", "w", encoding="utf-8"), ensure_ascii=False)
PY
python3 "$S/backbone.py" blocos arco.transcript.json >/dev/null
set +e; python3 "$S/backbone.py" relatorio arco.backbone.json 2>/dev/null; RC=$?; set -e
[[ $RC == 2 ]] || { echo "plano com etapa vazia devia sair com 2 (saiu $RC)"; exit 1; }
python3 - "$S" <<'PY'
import json, subprocess, sys
S = sys.argv[1]
def roda(*a):
    return subprocess.run([sys.executable, f"{S}/backbone.py", *a], capture_output=True, text=True, encoding="utf-8")
p = json.load(open("arco.backbone.json", encoding="utf-8"))
ordem = ["desafio", "identificacao", "metodo", "causa", "solucao", "motivacao", "conclusao"]
assert [b["sugestao"] for b in p["blocos"]] == ordem, [b["sugestao"] for b in p["blocos"]]   # a heurística acerta o caso claro
assert all(b["etapa"] is None for b in p["blocos"]) and len(p["etapas"]) == 7
for b, e in zip(p["blocos"], ordem):
    b["etapa"] = e
json.dump(p, open("arco.backbone.json", "w", encoding="utf-8"), ensure_ascii=False)
r = json.loads(roda("relatorio", "arco.backbone.json", "--json").stdout)
assert r["ausentes"] == [] and r["inversoes"] == [["metodo", "causa"], ["metodo", "solucao"]], r
md = open("arco.backbone.md", encoding="utf-8").read()
assert "Método aparece antes de Causa" in md and "| Conclusão | sim | 1 |" in md
# corte: uma de cada etapa; ordem da gravação por padrão, ordem do arco (com aviso de inversão) sob --reordenar
assert roda("montar", "arco.backbone.json", "--target", "40").returncode == 0
k = json.load(open("arco.backbone.keep.json", encoding="utf-8"))
assert len(k["keep"]) == 7 and k["ordem"] == "gravacao" and k["invertidos"] == [] and k["keep"] == sorted(k["keep"]), k
x = roda("montar", "arco.backbone.json", "--target", "40", "--reordenar", "--out", "arco.r.json")
kr = json.load(open("arco.r.json", encoding="utf-8"))
assert [b["etapa"] for b in kr["blocos"]] == ["desafio", "identificacao", "causa", "solucao", "metodo", "motivacao", "conclusao"]
assert kr["invertidos"] == [[5, 3]] and "foi gravado antes" in x.stderr, (kr["invertidos"], x.stderr)
# etapa que falta e bloco fora do arco aparecem no relatório; etapa desconhecida é recusada
p["blocos"][3]["etapa"] = "fora"; p["blocos"][6]["etapa"] = "fora"
json.dump(p, open("falta.backbone.json", "w", encoding="utf-8"), ensure_ascii=False)
r = json.loads(roda("relatorio", "falta.backbone.json", "--json").stdout)
assert r["ausentes"] == ["causa", "conclusao"] and r["duracao_fora"] > 5, r
assert "**Etapas ausentes:** Causa, Conclusão" in open("falta.backbone.md", encoding="utf-8").read()
assert roda("montar", "falta.backbone.json", "--target", "40").returncode == 0
kf = json.load(open("falta.backbone.keep.json", encoding="utf-8"))
assert len(kf["keep"]) == 5 and all(b["etapa"] not in ("causa", "conclusao", "fora") for b in kf["blocos"]), kf
p["blocos"][0]["etapa"] = "abertura"
json.dump(p, open("ruim.backbone.json", "w", encoding="utf-8"), ensure_ascii=False)
assert roda("relatorio", "ruim.backbone.json").returncode != 0
PY
# fala sem marcador de etapa (tutorial): a sugestão vem só da posição, com confiança baixa, e o script avisa
python3 -c 'import json; json.dump({"duration": 40, "segments": [{"start": i * 8.0, "end": i * 8.0 + 5, "text": "Aqui a gente clica no menu e escolhe a opção de exportar o arquivo."} for i in range(5)]}, open("tuto.transcript.json", "w", encoding="utf-8"))'
python3 "$S/backbone.py" blocos tuto.transcript.json 2>aviso.txt >/dev/null
grep -q "sem marcador de etapa" aviso.txt
python3 -c 'import json; b = json.load(open("tuto.backbone.json", encoding="utf-8"))["blocos"]; assert len(b) == 5 and all(x["confianca"] <= 0.3 for x in b), b'
pass "backbone.py: sugestão por etapa, plano vazio recusado, relatório (ausentes, inversões), corte por etapa na ordem da gravação e do arco; aviso em fala sem marcador"
python3 "$S/checklist_ass.py" in.mp4 itens.json hl.transcript.json --burn out_check.mp4 2>erros.txt >/dev/null
grep -q "Sem gatilho" erros.txt && grep -c "Dialogue" itens.ass | grep -q "^5$" && test -s out_check.mp4
pass "checklist_ass.py: 2 itens no tempo da fala, 1 sem gatilho avisado"

# identidade do projeto (ADR-17): com marca/marca.json, lettering, checklist e legenda por palavra usam fonte e cores
# da marca; argumento explícito vence; --marca nao volta ao padrão do script
FD=$(caminho "$(pasta_da_fonte "DejaVu Sans" bold)")
mkdir -p marca && cat > marca/marca.json <<JSON
{"nome": "Teste", "cores": {"fundo": "#0B2545", "acento": "#2DD4BF", "texto": "#F8FAFC"},
 "fonte": {"familia": "Marca Sans", "arquivos": {"bold": "$FD/DejaVuSans-Bold.ttf"}},
 "legenda": {"espaco_largo": true}}
JSON
python3 "$S/lettering_ass.py" out_tomada.mp4 textos.json --burn out_lettering_m.mp4 >/dev/null
grep -q "^Style: Base,Marca Sans," textos.ass && grep -q '1c&H00FCFAF8&' textos.ass && grep -q '1c&H00BFD42D&' textos.ass && test -s out_lettering_m.mp4
python3 "$S/lettering_ass.py" out_tomada.mp4 textos.json --font "Outra" >/dev/null && grep -q "^Style: Base,Outra," textos.ass
python3 "$S/lettering_ass.py" out_tomada.mp4 textos.json --marca nao >/dev/null
grep -q "^Style: Base,DejaVu Sans," textos.ass && grep -q '1c&H004FD5FF&' textos.ass
python3 "$S/checklist_ass.py" in.mp4 itens.json hl.transcript.json 2>/dev/null >/dev/null
grep -q "^Style: Item,Marca Sans," itens.ass && grep -q '3c&H00BFD42D&' itens.ass
python3 "$S/checklist_ass.py" in.mp4 itens.json hl.transcript.json --accent "#112233" 2>/dev/null >/dev/null && grep -q '3c&H00332211&' itens.ass
python3 "$S/legenda_palavra.py" in.mp4 pal.transcript.json --ass m.ass >/dev/null
grep -q "^Style: Palavra,Marca Sans,96,&H00FCFAF8&" m.ass && grep -q '&H00BFD42D&' m.ass && grep -q '\\h {' m.ass
python3 "$S/legenda_palavra.py" in.mp4 pal.transcript.json --marca nao --ass n.ass >/dev/null
grep -q "^Style: Palavra,Montserrat,96,&H00FFFFFF&" n.ass && ! grep -q '\\h {' n.ass
[[ "$(python3 "$S/marca_cli.py" force-style --tamanho 20)" == "FontName=Marca Sans,FontSize=20,Bold=1,PrimaryColour=&H00FCFAF8,"* ]]
[[ "$(python3 "$S/marca_cli.py" fontsdir)" == "$FD" && -z "$(python3 "$S/marca_cli.py" fontsdir --marca nao)" ]]
python3 - "$ROOT" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(sys.argv[1], "skills", "videoaula", "scripts"))
import marca_aula
pad = {"fundo_centro": "#131C33", "fundo_borda": "#0B1220", "acento": "#4B8BBE", "destaque": "#FFD43B", "texto": "#F1F5F9", "texto2": "#94A3B8"}
m = marca_aula.carregar({})
c = marca_aula.cores(m, pad)
assert c == {"fundo_centro": "#0B2545", "fundo_borda": "#0B2545", "acento": "#2DD4BF", "destaque": "#2DD4BF", "texto": "#F8FAFC", "texto2": "#F8FAFC"}, c
assert marca_aula.fonte_arquivo(m, 800).endswith("DejaVuSans-Bold.ttf") and marca_aula.cores(m, {"acento": "#000000"}) == {"acento": "#2DD4BF"}
n = marca_aula.carregar({"marca": False})
assert marca_aula.cores(n, pad) == pad and marca_aula.fonte_arquivo(n, 800) is None
PY
rm -rf marca
python3 "$S/lettering_ass.py" out_tomada.mp4 textos.json >/dev/null && grep -q "^Style: Base,DejaVu Sans," textos.ass
pass "marca nos scripts: lettering, checklist e legenda por palavra (fonte, cores, espaço largo), argumento vence, --marca nao, force-style, videoaula"

# estilos cartao e capa
echo '[{"text":"Funciona?","start":0,"end":1,"style":"cartao","autor":"@x"},{"text":"A\\NB","start":1,"end":2,"style":"capa","kicker":"k"}]' > t2.json
python3 "$S/lettering_ass.py" in.mp4 t2.json >/dev/null && grep -q "Cartao" t2.ass && grep -q "\\p1" t2.ass
pass "lettering_ass.py: estilos cartao e capa"

# video-animado: narração com stub do edge-tts, cenas sintéticas, montagem e folha
VA="$ROOT/skills/video-animado/scripts"
mkdir -p va && cd va
cat > cenas.json <<'JSON'
{"slug":"va","glossary":{"operator":"operêitor","PDV":"pê dê vê"},"cenas":[
 {"id":"S1","classe":"S1","titulo":"Um","narracao":"O operator monta tudo na ordem certa. Em menos de três minutos, o ambiente está pronto."},
 {"id":"S2","classe":"S2","titulo":"Dois","narracao":"Se uma peça do PDV cai, ele recria sozinho."},
 {"id":"V1","classe":"V1","titulo":"","duracao":1.5},
 {"id":"X1","video":"ex/x.mp4","audio":"ex/x.wav","volume":0.5}]}
JSON
# X1: bloco pronto com áudio próprio (como um exemplo tocado do /partitura): 1,2 s de seno
mkdir -p ex && ffmpeg -v error -y -f lavfi -i "sine=f=440:d=1.2" -ar 48000 -ac 2 ex/x.wav \
  && ffmpeg -v error -y -f lavfi -i "color=c=0x3b0764:size=640x360:rate=30:duration=1.2" -c:v libx264 -pix_fmt yuv420p ex/x.mp4
PYTHONPATH="$ROOT/tests/stub" python3 "$VA/tts_cenas.py" cenas.json --out tts >/dev/null
test -s tts/S1.mp3 && test -s tts/S1.words.json && python3 -c "
import json; t=json.load(open('tts/tempos.json')); assert t['V1']['mudo'] and t['S1']['total']>t['S1']['fala']>0, t
assert t['X1']['mudo'] and t['X1']['audio'] == 'ex/x.wav' and abs(t['X1']['total'] - 1.2) < 0.01, t['X1']"
grep -q "operêitor" tts/S1.hash || true
mkdir -p mp4 && for id in S1 S2 V1; do
  d=$(python3 -c "import json; print(json.load(open('tts/tempos.json'))['$id']['total'])")
  [[ "$id" == "S1" ]] && d=$(python3 -c "print($d - 0.1)")      # S1 sai 3 quadros curta, como o Manim faz
  ffmpeg -v error -y -f lavfi -i "color=c=0x0f172a:size=640x360:rate=30:duration=$d" -c:v libx264 -pix_fmt yuv420p mp4/$id.mp4
done
python3 "$VA/montar_cenas.py" cenas.json mp4 --tts tts --saida out/va.mp4 --legenda leg/va.srt --roteiro rot/va.md > montar.log
test -s out/va.mp4 && test -s leg/va.srt && test -s rot/va.md
grep -q "O operator monta tudo na ordem certa." leg/va.srt && ! grep -q "operêitor" leg/va.srt
grep -q "Se uma peça do PDV cai" leg/va.srt && ! grep -q "pê dê vê" leg/va.srt     # sigla que vira 3 palavras faladas
python3 -c "
import json; ws=[w['word'] for s in json.load(open('trabalho/va/montagem/palavras.transcript.json'))['segments'] for w in s['words']]
assert 'PDV' in ws and 'pê' not in ws and ws[0] == 'O', ws"
A=$(ffprobe -v error -select_streams a:0 -show_entries stream=sample_rate -of csv=p=0 out/va.mp4); [[ "$A" == "48000" ]]
python3 - <<'PY'
import json, subprocess
t = json.load(open("tts/tempos.json"))
alvo = sum(round(v["total"] * 30) / 30 for v in t.values())
pr = lambda st: float(subprocess.run(["ffprobe", "-v", "error", "-select_streams", st, "-show_entries", "stream=duration", "-of", "csv=p=0", "out/va.mp4"], capture_output=True, text=True).stdout)
v, a = pr("v:0"), pr("a:0")
assert abs(v - alvo) < 0.04 and abs(a - alvo) < 0.1, (v, a, alvo)   # a cena curta foi completada; vídeo e áudio fecham com a narração
# o bloco X1 (último) leva o áudio próprio, não silêncio
import re
ini = alvo - round(t["X1"]["total"] * 30) / 30 + 0.1
err = subprocess.run(["ffmpeg", "-v", "info", "-ss", f"{ini:.3f}", "-t", "1.0", "-i", "out/va.mp4", "-af", "volumedetect", "-f", "null", "-"], capture_output=True, text=True).stderr
mv = float(re.search(r"mean_volume: (-?[\d.]+) dB", err).group(1)); assert mv > -30, (mv, ini)
PY
grep -q "AVISO S1" montar.log && grep -q "LUFS" montar.log
pass "video-animado: tts_cenas (stub), montar_cenas (duração = narração mesmo com cena curta, bloco com áudio próprio, legenda com grafia original, 48 kHz, normalização) e roteiro"
python3 "$VA/montar_cenas.py" cenas.json mp4 --tts tts --cenas S2 --saida out/p.mp4 --legenda leg/p.srt >/dev/null && test -s out/p.mp4
python3 "$VA/folha_cenas.py" cenas.json mp4 --fracao 0.9 --saida folha.png >/dev/null && test -s folha.png
pass "video-animado: piloto por --cenas e folha_cenas"
cd ..

# videoaula: remap de tempos, EDL e legenda com dados sintéticos (sem IA, sem render)
VA2="$ROOT/skills/videoaula/scripts"
mkdir -p va2 && cd va2
# corte sintético: 30 fps; mantidos [0,10s) e [12,20s); removido [10,12s)
echo '{"version":"1","chunks":[[0,300,1],[300,360,99999],[360,600,1]]}' > corte.v1.json
echo '[{"start":0,"end":5,"kind":"locutor"},{"start":5,"end":15,"kind":"quadro"},{"start":15,"end":20,"kind":"codigo"}]' > cenas.json
python3 - <<'PY'
import json
segs=[]
def seg(t0,text):
    ws=[]; cur=t0
    for w in text.split():
        ws.append({"start":round(cur,2),"end":round(cur+0.4,2),"word":" "+w}); cur+=0.5
    segs.append({"start":t0,"end":round(cur,2),"text":text,"words":ws})
seg(1.0,"Olá turma hoje vamos ver variáveis.")
seg(9.0,"Este trecho vai ser cortado no meio.")
seg(16.0,"E agora o código no editor.")
json.dump({"source":"x","language":"pt","duration":20,"segments":segs},open("in.transcript.json","w"),ensure_ascii=False)
PY
python3 "$VA2/remap_tempos.py" corte.v1.json cenas.json in.transcript.json --out . >/dev/null
python3 - <<'PY'
import json
c=json.load(open("cenas_corte.json")); t=json.load(open("transcript_corte.json"))
assert abs(t["duration"]-18.0)<1e-6, t["duration"]
assert [x["kind"] for x in c]==["locutor","quadro","codigo"], c
assert abs(c[2]["cut_start"]-13.0)<1e-6 and abs(c[2]["cut_end"]-18.0)<1e-6, c[2]   # 15s original -> 13s no corte
w=[w for s in t["segments"] for w in s["words"] if w["word"].strip()=="editor."][0]
assert abs(w["start"]-(16.0+2.5-2.0))<0.05, w                                          # palavra depois do corte desloca 2 s
PY
pass "videoaula: remap_tempos.py (cenas e palavras no tempo do corte)"
mkdir -p identidade && echo '{}' > identidade/l3_geo.json
cat > aula.json <<'JSON'
{"corte":"corte.mp4","corte_v1":"corte.v1.json","transcript":"in.transcript.json","cenas_corte":"cenas_corte.json","identidade":"identidade","manim":"manim","mattes":"mattes","blocos":"blocos",
 "cartela_dur":2.0,"capitulos":[{"n":1,"titulo":"Variáveis","inicio":5.0}],"diagramas":[{"cena":"D1","inicio":5.0,"fim":13.0}],
 "circulo":{"cx":1596,"cy":827,"r":186},"codigo_grupos":[{"grupo":"A","orig_ini":15,"orig_fim":20,"crop":[0,0,830,900]}]}
JSON
python3 "$VA2/montar_aula.py" aula.json edl > edl.txt
grep -q "sep " edl.txt && grep -q "D1" edl.txt && grep -q "duração final: 20.0s" edl.txt
# cartela num ponto com lacuna entre cenas (13.0 -> 13.033): tem de entrar mesmo assim, uma vez só
python3 - <<'PY'
import json
c=json.load(open("cenas_corte.json")); c[2]["cut_start"]=13.033; json.dump(c,open("cenas_corte2.json","w"))
a=json.load(open("aula.json")); a["cenas_corte"]="cenas_corte2.json"; a["capitulos"].append({"n":2,"titulo":"Código","inicio":13.0}); json.dump(a,open("aula2.json","w"))
PY
python3 "$VA2/montar_aula.py" aula2.json edl > edl2.txt && [[ "$(grep -c " sep " edl2.txt)" == "2" ]]
[[ "$(python3 "$VA2/montar_aula.py" aula.json map 7.0)" == "9.000" ]]
pass "videoaula: montar_aula.py edl (cartela inserida) e map (corte -> final)"
echo '{"fixes":{"9.0":null},"corr":[["turma","pessoal"]]}' > ajustes.json
python3 "$VA2/legenda_aula.py" aula.json corte.v1.json in.transcript.json out.srt --ajustes ajustes.json >/dev/null
grep -q "Olá pessoal" out.srt && ! grep -q "cortado no meio" out.srt && grep -q "00:00:16,000 --> " out.srt
pass "videoaula: legenda_aula.py (ajustes, remoção da frase cortada, deslocamento da cartela)"
python3 - <<'PY'
import json; c=json.load(open("aula.json")); c.update({"slug":"t","titulo":"Fundamentos do Python","kicker":"AULA 01"}); json.dump(c,open("aula.json","w"))
PY
python3 "$VA2/publicar_aula.py" aula.json --saida pub/t --sem-thumb >/dev/null
grep -q "^00:00 Abertura" pub/t.youtube.md && grep -q "^00:07 Variáveis" pub/t.youtube.md
pass "videoaula: publicar_aula.py (capítulos do YouTube nos tempos finais)"
cd ..

bash -n "$S"/*.sh "$ROOT"/skills/videoaula/scripts/*.sh "$ROOT"/skills/gravar/scripts/*.sh && python3 -c 'import ast, sys; [ast.parse(open(f, encoding="utf-8").read(), f) for f in sys.argv[1:]]' "$S"/*.py "$ROOT"/skills/video-docs/scripts/*.py "$ROOT"/skills/video-animado/scripts/*.py "$ROOT"/skills/video-animado/templates/*.py "$ROOT"/skills/videoaula/scripts/*.py "$ROOT"/skills/videoaula/templates/*.py "$ROOT"/skills/gravar/scripts/*.py
pass "sintaxe de todos os scripts"

# frontmatter de todos os skills
for f in "$ROOT"/skills/*/SKILL.md; do
  head -1 "$f" | grep -q '^---$' && grep -q '^name: ' "$f" && grep -q '^description: ' "$f" \
    || { echo "frontmatter inválido: $f"; exit 1; }
done
pass "frontmatter dos $(ls -d "$ROOT"/skills/*/ | wc -l) skills"
python3 -c "import json; json.load(open('$ROOT/.claude-plugin/plugin.json')); json.load(open('$ROOT/.claude-plugin/marketplace.json'))"
pass "manifestos JSON válidos"
echo "smoke ok"
