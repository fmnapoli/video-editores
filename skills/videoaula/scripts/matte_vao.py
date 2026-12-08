#!/usr/bin/env python3
"""Tira do recorte o fundo claro que sobra em vãos fechados da silhueta (entre o arco do headset e a cabeça, por exemplo).

O segmentador trata o vão como parte da pessoa, e a parede aparece como uma mancha clara sobre o fundo novo. Este
passo troca pelo fundo os pixels que, na gravação original, são claros e sem cor, estão dentro da máscara, perto da
borda dela e na faixa de cima do quadro. Manchas que não encostam na borda (brilho na testa, reflexo nos óculos) ficam.

Uso: uv run --with opencv-python-headless --with numpy python matte_vao.py VIDEO INI BASE FUNDO.png SAIDA.mp4
       [--brilho 128] [--saturacao 50] [--borda 48] [--toca 14] [--faixa 0.42] [--area 40] [--fps 30]
       [--conferir T FOLHA.png]

  VIDEO, INI   a gravação original e o início do trecho, como foram passados ao matte.py
  BASE         o OUT_BASE do matte.py: lê BASE.mp4 (composto) e BASE_alpha.mp4 (máscara)
  FUNDO.png    o mesmo fundo do matte.py
  --brilho     valor mínimo (0–255) e --saturacao máxima (0–255) do que conta como fundo claro
  --borda      distância máxima da borda da máscara, em pixels, e --toca o quanto a mancha precisa chegar perto dela
  --faixa      fração de cima do quadro onde procurar (o vão do headset fica acima dos ombros)
  --conferir   não grava o vídeo: salva em FOLHA.png o quadro do instante T antes, depois e a mancha encontrada

Pensado para parede clara e lisa; fundo escuro ou colorido pede outros limites, e roupa clara perto da borda, dentro
da faixa, seria apagada junto (baixe --faixa). Sempre confira um quadro antes de processar a tomada.
"""
import argparse, os, pathlib, subprocess, sys
import cv2
import numpy as np


def _raiz_pacote(arquivo):
    for d in pathlib.Path(arquivo).resolve().parents:
        if (d / "video_editores" / "__init__.py").is_file():
            return str(d)
    return str(pathlib.Path(arquivo).resolve().parents[1])


sys.path.insert(0, os.environ.get("VE_PKG_DIR") or _raiz_pacote(__file__))
from video_editores.nucleo.ffmpeg import codec_video  # noqa: E402


def mancha(cru, alfa, a, dil):
    """Máscara (float 0–1, altura da faixa) do fundo claro dentro do recorte, só o que encosta na borda dele."""
    Y = int(cru.shape[0] * a.faixa)
    hsv = cv2.cvtColor(cru[:Y], cv2.COLOR_BGR2HSV)
    claro = ((hsv[..., 2] > a.brilho) & (hsv[..., 1] < a.saturacao)).astype(np.uint8)
    dentro = (alfa > 60).astype(np.uint8)
    dist = cv2.distanceTransform(dentro[:Y + a.borda + 12], cv2.DIST_L2, 3)[:Y]
    m = claro & dentro[:Y] & (dist < a.borda).astype(np.uint8)
    m = cv2.morphologyEx(m, cv2.MORPH_OPEN, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (3, 3)))
    n, rot, st, _ = cv2.connectedComponentsWithStats(m)
    perto = np.full(n, 1e9, np.float32)
    np.minimum.at(perto, rot.ravel(), dist.ravel())
    fica = (perto <= a.toca) & (st[:, cv2.CC_STAT_AREA] >= a.area)
    fica[0] = False
    return cv2.dilate(fica[rot].astype(np.uint8), dil).astype(np.float32)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("video"); ap.add_argument("ini", type=float); ap.add_argument("base"); ap.add_argument("fundo"); ap.add_argument("saida")
    ap.add_argument("--brilho", type=int, default=128); ap.add_argument("--saturacao", type=int, default=50)
    ap.add_argument("--borda", type=int, default=48); ap.add_argument("--toca", type=float, default=14)
    ap.add_argument("--faixa", type=float, default=0.42); ap.add_argument("--area", type=int, default=40)
    ap.add_argument("--fps", type=int, default=30); ap.add_argument("--conferir", nargs=2, metavar=("T", "FOLHA.png"))
    a = ap.parse_args()
    comp, alfa = a.base + ".mp4", a.base + "_alpha.mp4"
    for f in (a.video, comp, alfa, a.fundo):
        if not os.path.isfile(f): sys.exit(f"não achei {f}")
    if os.path.abspath(a.saida) in (os.path.abspath(comp), os.path.abspath(a.video)): sys.exit("a saída não pode ser uma das entradas")
    W, H = (int(x) for x in subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height",
                                            "-of", "csv=p=0", comp], capture_output=True, text=True).stdout.strip().split(",")[:2])
    n = W * H
    salto = float(a.conferir[0]) if a.conferir else 0.0

    def ler(src, pix, ss, vf=None):
        cmd = ["ffmpeg", "-v", "error", "-ss", f"{ss:.3f}", "-i", src] + (["-vf", vf] if vf else []) + ["-f", "rawvideo", "-pix_fmt", pix, "-"]
        return subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=n * 3)

    pc, pa = ler(comp, "bgr24", salto), ler(alfa, "gray", salto)
    pv = ler(a.video, "bgr24", a.ini + salto, f"fps={a.fps},scale={W}:{H}")
    fundo = cv2.resize(cv2.imread(a.fundo), (W, H)).astype(np.float32)
    sai = None
    if not a.conferir:
        os.makedirs(os.path.dirname(os.path.abspath(a.saida)), exist_ok=True)
        sai = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{W}x{H}", "-r", str(a.fps), "-i", "-",
                                *codec_video(crf=17), "-movflags", "+faststart", a.saida], stdin=subprocess.PIPE)
    dil = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (7, 7))
    Y = int(H * a.faixa); Yf = min(H, Y + 12); ant, i, trocados = None, 0, 0
    while True:
        bc, ba, bv = pc.stdout.read(n * 3), pa.stdout.read(n), pv.stdout.read(n * 3)
        if len(bc) < n * 3 or len(ba) < n or len(bv) < n * 3: break
        C = np.frombuffer(bc, np.uint8).reshape(H, W, 3); A = np.frombuffer(ba, np.uint8).reshape(H, W); V = np.frombuffer(bv, np.uint8).reshape(H, W, 3)
        m = np.zeros((Yf, W), np.float32); m[:Y] = mancha(V, A, a, dil)
        ant = m if ant is None else np.maximum(m, ant * 0.5)          # segura meio quadro: a mancha não pisca
        f = cv2.GaussianBlur(ant, (0, 0), 2.2)[..., None]
        o = C.copy(); o[:Yf] = (C[:Yf] * (1 - f) + fundo[:Yf] * f).astype(np.uint8)
        trocados += int((ant > 0.5).sum()); i += 1
        if a.conferir:
            y1 = min(H, Yf + H // 6); x0, x1 = W // 5, W - W // 5
            folha = np.hstack([C[:y1, x0:x1], o[:y1, x0:x1], cv2.cvtColor((np.pad(ant, ((0, H - Yf), (0, 0)))[:y1, x0:x1] * 255).astype(np.uint8), cv2.COLOR_GRAY2BGR)])
            cv2.imwrite(a.conferir[1], folha)
            print(f"ok -> {a.conferir[1]} (antes | depois | mancha) em t={salto:g} s: {int((ant > 0.5).sum())} px trocados")
            break
        sai.stdin.write(o.tobytes())
    for p in (pc, pa, pv):
        p.kill()
    if sai:
        sai.stdin.close(); sai.wait()
        if not i: sys.exit("nenhum quadro lido")
        print(f"ok -> {a.saida}: {i} quadros, {trocados / i:.0f} px trocados por quadro em média")
    elif not i:
        sys.exit("nenhum quadro lido no instante pedido")


if __name__ == "__main__":
    main()
