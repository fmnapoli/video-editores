#!/usr/bin/env python3
"""Corta o aquecimento do começo de uma tomada gravada pelo `gravar_tomada.sh`, no instante anotado em `.inicio`.

Uso:
  python3 aparar_tomada.py TOMADA.mkv [SAIDA.mkv] [--margem 0.3] [--inicio S] [--fim S]

Lê `TOMADA.inicio` (segundos até o fim da contagem) e grava a tomada a partir de `inicio - margem`.
`--inicio` vale no lugar do arquivo (tomada gravada por outro programa); `--fim` corta também o final.
Saída padrão: `TOMADA_c.mkv` ao lado da entrada (H.264 + FLAC). A entrada não é alterada, e todo o trabalho
seguinte (recorte, transcrição, montagem) usa o tempo da tomada aparada. Recodifica: o corte cai no quadro
exato, o que a cópia de fluxo (que só corta em quadro-chave) não garante.
"""
import argparse
import os
import pathlib
import subprocess
import sys


def _raiz_pacote(arquivo):
    for d in pathlib.Path(arquivo).resolve().parents:
        if (d / "video_editores" / "__init__.py").is_file():
            return str(d)
    return str(pathlib.Path(arquivo).resolve().parents[1])


sys.path.insert(0, os.environ.get("VE_PKG_DIR") or _raiz_pacote(__file__))
from video_editores.nucleo.ffmpeg import codec_video  # noqa: E402


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("tomada")
    ap.add_argument("saida", nargs="?")
    ap.add_argument("--margem", type=float, default=0.3, help="segundos mantidos antes do instante de início")
    ap.add_argument("--inicio", type=float, help="instante de início em segundos (no lugar do arquivo .inicio)")
    ap.add_argument("--fim", type=float, help="instante final em segundos, no tempo da tomada original")
    a = ap.parse_args()
    ent = pathlib.Path(a.tomada)
    if not ent.is_file():
        sys.exit(f"não achei {ent}")
    ini = a.inicio
    if ini is None:
        marca = ent.with_suffix(".inicio")
        if not marca.is_file():
            sys.exit(f"não achei {marca}; passe --inicio S")
        ini = float(marca.read_text().strip())
    corte = max(0.0, ini - a.margem)
    saida = pathlib.Path(a.saida) if a.saida else ent.with_name(ent.stem + "_c" + ent.suffix)
    if saida.resolve() == ent.resolve():
        sys.exit("a saída não pode ser a própria tomada")
    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-ss", f"{corte:.3f}", "-i", str(ent)]
    if a.fim is not None:
        if a.fim <= corte:
            sys.exit("--fim precisa ser depois do início")
        cmd += ["-t", f"{a.fim - corte:.3f}"]
    cmd += [*codec_video(crf=14), "-c:a", "flac", str(saida)]
    subprocess.run(cmd, check=True)
    d = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(saida)],
                       capture_output=True, text=True).stdout.strip()
    print(f"ok -> {saida} ({float(d):.2f} s; cortados {corte:.2f} s do começo)")


if __name__ == "__main__":
    main()
