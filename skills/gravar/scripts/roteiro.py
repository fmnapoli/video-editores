#!/usr/bin/env python3
"""Lê o roteiro de fala (Markdown ou texto) que o teleprompter rola e separa partes, falas, marcações e pausas.

Uso:
  python3 roteiro.py ROTEIRO.md                  lista as partes, com nº de falas, palavras e duração estimada
  python3 roteiro.py ROTEIRO.md --parte 2        mostra as falas da parte 2 (número ou trecho do título)
  python3 roteiro.py ROTEIRO.md --parte 2 --json a mesma coisa em JSON (o que o teleprompter usa)
  [--pps 2.2]  palavras por segundo da estimativa

Formato do roteiro:
  ## Título da parte            cada `## ` abre uma parte (sem `## `, o arquivo inteiro é uma parte só)
  1. Primeira fala.             itens numerados são as falas; sem itens numerados, cada parágrafo é uma fala
  2. Segunda, com **palavra obrigatória**, (dica que não se fala) e pausa no fim. [pausa 2]
  3. Gesto guiado, sem fala. [pausa 4: olhe para a câmera e clique]
  Se a parte tiver uma linha `**FALAS**`, só o que vem depois dela é lido (o que vem antes são notas de direção).
"""
import argparse
import json
import pathlib
import re
import sys

_PAUSA = re.compile(r"\[pausa\s+(\d+(?:[.,]\d+)?)\s*(?::\s*(.*?))?\]\s*$", re.I)
PAUSA_PADRAO = "em silêncio, olhando para a câmera"


def partes(texto: str) -> list:
    """[(título, corpo)] na ordem do arquivo. Sem `## `, uma parte só, com o título do `# ` (ou vazio)."""
    blocos = re.split(r"(?m)^##[ \t]+(.+?)[ \t]*$", texto)
    if len(blocos) == 1:
        m = re.search(r"(?m)^#[ \t]+(.+?)[ \t]*$", texto)
        corpo = texto if not m else texto[:m.start()] + texto[m.end():]
        return [(m.group(1).strip() if m else "", corpo)]
    return [(blocos[i].strip(), blocos[i + 1]) for i in range(1, len(blocos), 2)]


def falas(corpo: str) -> list:
    """Falas de uma parte, como texto cru (com as marcações)."""
    if "**FALAS**" in corpo:
        corpo = corpo.split("**FALAS**", 1)[1]
    corpo = re.split(r"(?m)^---+\s*$", corpo)[0]
    linhas = corpo.splitlines()
    if any(re.match(r"^\s*\d+[.)]\s+\S", ln) for ln in linhas):
        out, atual = [], None
        for ln in linhas:
            item = re.match(r"^\s*\d+[.)]\s+(.*)", ln)
            if item:
                if atual:
                    out.append(atual)
                atual = item.group(1).strip()
            elif atual and ln.strip():
                atual += " " + ln.strip()
            elif atual:
                out.append(atual)
                atual = None
        if atual:
            out.append(atual)
        return out
    paragrafos = [" ".join(x.strip() for x in p.splitlines() if x.strip()) for p in re.split(r"\n\s*\n", corpo)]
    return [p for p in paragrafos if p and not p.startswith(("#", ">", "|"))]


def palavras(fala: str) -> list:
    """[(texto, estilo)]: 'n' normal, 'b' obrigatória (entre **), 'd' dica entre parênteses (não se fala),
    'p' pausa combinada (texto = segundos, e o que fazer vem em `pausa()`)."""
    m = _PAUSA.search(fala)
    if m:
        fala = fala[:m.start()].rstrip()
    out = []
    for i, pedaco in enumerate(re.split(r"\*\*", fala)):
        for j, sub in enumerate(re.split(r"(\(.*?\))", pedaco)):
            for w in sub.split():
                out.append((w, "d" if j % 2 else ("b" if i % 2 else "n")))
    return out


def pausa(fala: str):
    """(segundos, o que fazer) da pausa no fim da fala, ou None."""
    m = _PAUSA.search(fala)
    if not m:
        return None
    return float(m.group(1).replace(",", ".")), (m.group(2) or PAUSA_PADRAO).strip()


def escolher(lista, qual):
    """Índice da parte pedida: número (1 = primeira) ou trecho do título, sem diferenciar maiúsculas."""
    if qual is None:
        return 0
    q = str(qual).strip()
    if q.isdigit() and 1 <= int(q) <= len(lista):
        return int(q) - 1
    achadas = [i for i, (t, _) in enumerate(lista) if q.lower() in t.lower()]
    if len(achadas) == 1:
        return achadas[0]
    nomes = "\n".join(f"  {i + 1}. {t or '(sem título)'}" for i, (t, _) in enumerate(lista))
    raise SystemExit(f"parte {qual!r}: {'mais de uma combina' if achadas else 'não encontrada'}. Partes do roteiro:\n{nomes}")


def carregar(caminho, qual=None) -> dict:
    """{"indice", "titulo", "falas": [{"texto", "palavras": [[w, estilo]], "pausa": [s, oque]|None}], "n_palavras", "pausas_s"}"""
    lista = partes(pathlib.Path(caminho).read_text(encoding="utf-8"))
    i = escolher(lista, qual)
    titulo, corpo = lista[i]
    fs = []
    for f in falas(corpo):
        fs.append({"texto": f, "palavras": [list(p) for p in palavras(f)], "pausa": list(pausa(f)) if pausa(f) else None})
    if not fs:
        raise SystemExit(f"a parte {i + 1} ({titulo or 'sem título'}) não tem falas")
    n = sum(1 for f in fs for w, e in f["palavras"] if e != "d" and re.search(r"\w", w))
    return {"indice": i + 1, "titulo": titulo, "falas": fs, "n_palavras": n,
            "pausas_s": sum(f["pausa"][0] for f in fs if f["pausa"])}


def duracao(parte: dict, pps=2.2) -> float:
    return parte["n_palavras"] / pps + parte["pausas_s"]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("roteiro")
    ap.add_argument("--parte", help="número (1 = primeira) ou trecho do título")
    ap.add_argument("--pps", type=float, default=2.2, help="palavras por segundo da estimativa")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()
    if a.parte is None and not a.json:
        lista = partes(pathlib.Path(a.roteiro).read_text(encoding="utf-8"))
        total = 0.0
        for i in range(len(lista)):
            try:
                p = carregar(a.roteiro, i + 1)
            except SystemExit:
                print(f"{i + 1:>3}. {lista[i][0] or '(sem título)'}: sem falas")
                continue
            d = duracao(p, a.pps)
            total += d
            print(f"{i + 1:>3}. {p['titulo'] or '(sem título)'}: {len(p['falas'])} falas, {p['n_palavras']} palavras, ~{d:.0f} s")
        print(f"total estimado: ~{total:.0f} s a {a.pps} palavras/s")
        return
    p = carregar(a.roteiro, a.parte)
    if a.json:
        json.dump(dict(p, duracao_s=round(duracao(p, a.pps), 1)), sys.stdout, ensure_ascii=False, indent=1)
        print()
        return
    print(f"Parte {p['indice']}: {p['titulo']}  (~{duracao(p, a.pps):.0f} s)")
    for k, f in enumerate(p["falas"], 1):
        print(f"{k:>3}. {f['texto']}")


if __name__ == "__main__":
    main()
